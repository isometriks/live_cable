# frozen_string_literal: true

module LiveCable
  class Component
    module CollectionStreams
      extend ActiveSupport::Concern

      # These are for dom_id: lambdas, each unless the component has its own.
      # Private, so templates still call the view's.
      module DomId
        private

        # @return [String]
        def dom_id(...) = ActionView::RecordIdentifier.dom_id(...)
      end

      module DomClass
        private

        # @return [String]
        def dom_class(...) = ActionView::RecordIdentifier.dom_class(...)
      end

      included do
        class_attribute :collection_streams, default: {}.freeze, instance_accessor: false, instance_predicate: false
      end

      class_methods do
        # @param name [Symbol]
        # @param initial [Proc, nil] the rows of a full render
        # @param dom_id [Proc, nil] a row's key, run on the component
        # @param limit [Integer, nil] the most rows the client keeps
        # @param keep [Symbol, nil] :first or :last (the default), the rows a
        #   full render keeps under the limit
        # @raise [ArgumentError] for a bad declaration or a name already taken
        # @return [void]
        def stream(name, initial = nil, dom_id: nil, limit: nil, keep: nil)
          check_stream_declaration(name, initial, dom_id, limit, keep)
          declaration = LiveCable::Stream::Declaration.new(name, initial, dom_id, limit, keep || :last)

          { dom_id: DomId, dom_class: DomClass }.each do |method, identifier|
            include identifier unless method_defined?(method) || private_method_defined?(method)
          end

          define_method(name) do
            raise LiveCable::Error,
              "`#{self.class.name}##{name}` is a collection stream: it holds no rows, so it can't be read or " \
              "enumerated. Render it with `<%= live_stream_for :#{name} do |#{declaration.row_name}| %>`, and " \
              'change it with `stream_insert`, `stream_update`, `stream_delete` or `stream_reset`'
          end

          self.collection_streams = collection_streams.merge(name => declaration).freeze
        end

        # @param variable [Symbol]
        # @return [void]
        def reactive(variable, ...)
          check_not_stream(variable, "declare reactive :#{variable}")
          super
        end

        # @param variable [Symbol]
        # @return [void]
        def shared(variable, ...)
          check_not_stream(variable, "declare shared :#{variable}")
          super
        end

        # @param name [Symbol]
        # @return [void]
        def reactive_query(name, ...)
          check_not_stream(name, "declare reactive_query :#{name}")
          super
        end

        # @param name [Symbol]
        # @return [void]
        def method_added(name)
          super
          check_not_stream(name, "define ##{name}")
        end

        # @param name [Symbol]
        # @param what [String] What the class tried, as the error says it
        # @raise [ArgumentError] when the name is a stream's
        # @return [void]
        def check_not_stream(name, what)
          return unless collection_streams.key?(name)

          raise ArgumentError, "#{self.name} can't #{what}: it is already a collection stream"
        end

        # @param name [Object]
        # @param initial [Object]
        # @param dom_id [Object]
        # @param limit [Object]
        # @param keep [Object]
        # @raise [ArgumentError]
        # @return [void]
        def check_stream_declaration(name, initial, dom_id, limit, keep)
          problem =
            if !name.is_a?(Symbol) || !name.match?(LiveCable::Rendering::Streams::NAME)
              "a stream's name is a Symbol of lowercase letters, digits and underscores that starts with a " \
                'letter or an underscore'
            elsif !initial.nil? && !initial.is_a?(Proc)
              "its initial value must be a proc or nil, got #{initial.inspect}"
            elsif !dom_id.nil? && !dom_id.is_a?(Proc)
              "dom_id: must be a proc, got #{dom_id.inspect}"
            elsif !limit.nil? && !(limit.is_a?(Integer) && limit.positive?)
              "limit: must be a positive Integer or nil, got #{limit.inspect}"
            elsif !keep.nil? && !%i[first last].include?(keep)
              "keep: must be :first or :last, got #{keep.inspect}"
            elsif !keep.nil? && limit.nil?
              'keep: needs a limit:'
            else
              stream_name_taken(name)
            end

          raise ArgumentError, "#{self.name} can't declare stream #{name.inspect}: #{problem}" if problem
        end

        # @param name [Symbol]
        # @return [String, nil] What already has the name, as the error says it
        def stream_name_taken(name)
          if collection_streams.key?(name)
            'it is already declared'
          elsif reactive_variables.include?(name) || shared_reactive_variables.include?(name)
            'it is already a reactive variable'
          elsif shared_variables.include?(name)
            'it is already a shared variable'
          elsif reactive_queries.key?(name)
            'it is already a reactive_query'
          elsif method_defined?(name) || (private_method_defined?(name) && !global_method?(name))
            "it is already a method (#{instance_method(name).owner.name}##{name})"
          end
        end

        # Kernel's private methods, such as format and select, which every object has
        #
        # @param name [Symbol]
        # @return [Boolean]
        def global_method?(name)
          Object.ancestors.include?(instance_method(name).owner)
        end

        private :method_added, :check_not_stream, :check_stream_declaration, :stream_name_taken, :global_method?
      end

      # Queue a row's insert for the next render that reaches the client. A
      # key the client already holds is replaced where it is.
      #
      # @param name [Symbol]
      # @param row [Object]
      # @param at [Symbol] :end or :start
      # @return [nil]
      def stream_insert(name, row, at: :end)
        changing_stream(name, __method__).insert(row, at:)
      end

      # Queue a row's update, which a client that doesn't hold its key ignores
      #
      # @param name [Symbol]
      # @param row [Object]
      # @return [nil]
      def stream_update(name, row)
        changing_stream(name, __method__).update(row)
      end

      # @param name [Symbol]
      # @param row_or_key [Object, String] a String is the row's key
      # @return [nil]
      def stream_delete(name, row_or_key)
        changing_stream(name, __method__).delete(row_or_key)
      end

      # Drop the queued ops and refill the stream from its initial lambda on
      # the next render that reaches the client, followed by later ops
      #
      # @param name [Symbol]
      # @return [nil]
      def stream_reset(name)
        changing_stream(name, __method__).reset
      end

      # Run the block holding the connection's lock, then send what changed,
      # also when the block raises or is left early. Inside an action, a callback or another
      # lock holder it only runs the block.
      #
      # @yield Changes the component's state or streams
      # @return [Object] the block's value
      def live_update
        connection = live_connection || raise(no_connection_error(__method__))

        if connection.synchronized?
          check_not_rendering(connection, __method__)
          return yield
        end

        connection.synchronize do
          raise no_connection_error(__method__) unless live_connection.equal?(connection)

          begin
            yield
          ensure
            # What the block changed stands however it ends, so the page gets it now
            connection.broadcast_changeset
          end
        end
      end

      # @api private
      # @param name [Symbol]
      # @return [LiveCable::Stream]
      def collection_stream_named(name)
        declaration = self.class.collection_streams.fetch(name) do
          declared = self.class.collection_streams.keys.map(&:inspect).join(', ').presence || 'none'
          raise LiveCable::Error, "#{self.class.name} has no stream #{name.inspect} (declared: #{declared})"
        end

        collection_stream_states[name] ||= LiveCable::Stream.new(declaration, self)
      end

      # @api private
      # @param name [Symbol]
      # @return [Array(String, LiveCable::Rendering::Streams::Stream), nil]
      #   The last rendered template and where it puts the stream, if it has it
      def rendered_collection_stream(name)
        stream = previous_live_template&.streams&.[](name)
        [previous_template_path, stream] if stream
      end

      # @api private
      # @param name [Symbol]
      # @return [Boolean] whether the client holds the stream where the last
      #   rendered template puts it
      def collection_stream_held?(name)
        stream = previous_live_template&.streams&.[](name)
        !stream.nil? && tree_tracker.held_stream?(previous_template_path, previous_live_template.statics, stream)
      end

      # @api private
      # @return [Boolean] whether a stream the client holds has ops or a reset
      #   to send. One it doesn't hold sends them with its next full render.
      def collection_streams_pending?
        collection_stream_states.any? { |name, stream| (stream.ops? || stream.reset?) && collection_stream_held?(name) }
      end

      # @api private
      # Drops what's queued for streams the client doesn't hold, which only a
      # render that shows them again would have sent. Before the client holds
      # anything for the template, the next render is a full one and sends it.
      # A render still to come may show one, so until it runs they are kept.
      #
      # @return [void]
      def discard_absent_stream_ops
        return if collection_stream_states.empty? || previous_live_template.nil?
        return if render_halted || live_connection.changeset_for(self).any?
        return unless tree_tracker.known?(previous_template_path, previous_live_template.statics)

        collection_stream_states.each { |name, stream| stream.discard unless collection_stream_held?(name) }
      end

      # @api private
      # @return [String, nil] why no render sends queued ops this cycle
      def collection_stream_ops_waiting
        if !subscribed?
          'before it subscribed'
        elsif render_halted
          'while a render callback halted its renders'
        end
      end

      # @api private
      # @return [void]
      def discard_stream_ops
        collection_stream_states.each_value(&:discard)
      end

      private

      # @return [Hash{Symbol=>LiveCable::Stream}] The streams changed or rendered so far
      def collection_stream_states
        @collection_stream_states ||= {}
      end

      # @param name [Symbol]
      # @param verb [Symbol] The stream_* method called
      # @raise [LiveCable::Error] without a live connection, outside its lock or while rendering
      # @return [LiveCable::Stream]
      def changing_stream(name, verb)
        stream = collection_stream_named(name)
        connection = live_connection || raise(no_connection_error(verb))

        unless connection.synchronized?
          raise LiveCable::Error, "#{self.class.name}##{verb} was called outside the connection lock: " \
                                  'wrap it in `live_update { … }`'
        end

        check_not_rendering(connection, verb)
        stream
      end

      # @param verb [Symbol]
      # @return [LiveCable::Error]
      def no_connection_error(verb)
        LiveCable::Error.new(
          "#{self.class.name}##{verb} needs a live connection: call it from an action, a `stream_from` " \
          "callback or `after_connect`; for the first page, return the rows from the stream's initial lambda"
        )
      end

      # @param connection [LiveCable::Connection]
      # @param verb [Symbol]
      # @raise [LiveCable::Error] while a component on the connection renders
      # @return [void]
      def check_not_rendering(connection, verb)
        return unless connection.rendering?

        raise LiveCable::Error, "#{self.class.name}##{verb} was called while rendering: queue stream changes " \
                                'in the action or callback'
      end
    end
  end
end
