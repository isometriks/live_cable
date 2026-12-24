# frozen_string_literal: true

module LiveCable
  class Component
    module ReactiveVariables
      extend ActiveSupport::Concern

      # A client may write a shared name only if every class sharing it declares
      # it writable. Keyed by class name so a reload replaces the entry.
      SHARED_DECLARATIONS = Concurrent::Map.new

      included do
        class_attribute :shared_variables, default: []
        class_attribute :reactive_variables, default: []
        class_attribute :shared_reactive_variables, default: []
        class_attribute :writable_reactive_variables, default: []
        class_attribute :allowed_actions, default: [].freeze, instance_accessor: false, instance_predicate: false
        class_attribute :actions_listed_by, instance_accessor: false, instance_predicate: false
      end

      class_methods do
        def all_reactive_variables
          reactive_variables + shared_reactive_variables
        end

        def reactive(variable, initial_value = nil, shared: false, writable: false)
          if shared
            self.shared_reactive_variables = (shared_reactive_variables || []).dup << variable
          else
            self.reactive_variables = (reactive_variables || []).dup << variable
          end

          if writable
            self.writable_reactive_variables = (writable_reactive_variables || []).dup << variable
          end

          create_reactive_variables(variable, initial_value, shared: shared)
          declare_shared(variable, writable:) if shared
        end

        def shared(variable, initial_value = nil)
          self.shared_variables = (shared_variables || []).dup << variable

          create_reactive_variables(variable, initial_value, shared: true)
          declare_shared(variable, writable: false)
        end

        # @return [Boolean] whether a client message may set the variable
        def client_writable?(variable)
          return false unless writable_reactive_variables.include?(variable)
          return true unless shared_reactive_variables.include?(variable)

          SHARED_DECLARATIONS.fetch(variable, {}).each_pair.all? do |owner, writable|
            writable || !still_guards?(owner, variable)
          end
        end

        # @api private
        # @return [Hash{Symbol => Boolean}] whether each shared name this class declares itself is writable
        def own_shared_declarations
          @own_shared_declarations ||= {}
        end

        # Lists the methods a client may call. A subclass that lists its own
        # allows only those.
        #
        # @param names [Array<Symbol>]
        # @return [Array<Symbol>]
        def actions(*names)
          self.actions_listed_by = self
          self.allowed_actions = names.map(&:to_sym).freeze
        end

        # @api private
        # @param name [Symbol]
        # @return [Boolean] whether a client may call it: a public one stops
        #   being an action once a subclass of the class that lists it makes it private
        def exposes_action?(name)
          return false unless allowed_actions.include?(name)
          return true if method_defined?(name) || !private_method_defined?(name)

          ancestors.none? { |ancestor| ancestor <= actions_listed_by && ancestor.method_defined?(name) }
        end

        private

        def declare_shared(variable, writable:)
          own_shared_declarations[variable] = writable
          SHARED_DECLARATIONS.compute_if_absent(variable) { Concurrent::Map.new }[name || self] = writable
        end

        # A reload leaves the entry of a class that was deleted or stopped guarding the name
        def still_guards?(owner, variable)
          if owner.is_a?(String)
            return true unless owner.match?(/\A[[:upper:]]\w*(::[[:upper:]]\w*)*\z/)

            owner = owner.safe_constantize
          end
          return false unless owner.is_a?(Class) && owner <= LiveCable::Component

          owner.own_shared_declarations[variable] == false
        end

        def create_reactive_variables(variable, initial_value, shared: false)
          unless initial_value.nil? || initial_value.is_a?(Proc)
            raise ArgumentError, "Initial value for :#{variable} must be a proc or nil"
          end

          define_method(variable) do
            container_name = shared ? Connection::SHARED_CONTAINER : live_id

            if live_connection
              return live_connection.get(container_name, self, variable, initial_value)
            elsif prerender_container.key?(variable)
              return prerender_container[variable]
            end

            return if initial_value.nil?

            prerender_container[variable] = LiveCable.call_default(initial_value, self)
          end

          define_method("#{variable}=") do |value|
            container_name = shared ? Connection::SHARED_CONTAINER : live_id

            if live_connection
              live_connection.set(container_name, variable, value)
            else
              prerender_container[variable] = value
            end
          end
        end
      end

      def all_reactive_variables
        self.class.all_reactive_variables
      end

      def dirty(*variables)
        variables.each do |variable|
          unless all_reactive_variables.include?(variable) || self.class.reactive_queries.key?(variable)
            raise LiveCable::Error, "Invalid reactive variable: #{variable}"
          end

          shared = self.class.shared_reactive_variables.include?(variable)
          container_name = shared ? Connection::SHARED_CONTAINER : live_id

          live_connection.dirty(container_name, variable)
        end
      end

      def defaults=(defaults)
        @defaults = (defaults || {}).symbolize_keys
      end

      # @api private
      def round_trip_defaults
        self.defaults = DefaultsSigner.round_trip(defaults, self.class)
      end

      def apply_defaults
        # Don't set defaults more than once
        return if defaults_applied

        defaults = (self.defaults || {}).symbolize_keys
        keys = all_reactive_variables & defaults.keys

        keys.each do |key|
          public_send("#{key}=", defaults[key])
        end

        @defaults_applied = true
      end

      # @api private
      # The child's wrappers don't carry the observers of the ones its parent
      # builds later, so the parent's in-place changes reach it only here.
      #
      # @param render_context [LiveCable::RenderContext] the parent's
      # @return [void]
      def mark_changed_props(render_context)
        digests = (defaults.keys & all_reactive_variables).filter_map do |variable|
          digest = render_context.prop_digest(public_send(variable))
          [variable, digest] if digest
        end.to_h

        previous = prop_digests || {}
        dirty(*digests.keys.select { |variable| previous.key?(variable) && previous[variable] != digests[variable] })
        self.prop_digests = digests
      end

      # @return [Hash]
      def prerender_container
        @prerender_container ||= {}
      end

      # @return [Boolean]
      attr_reader :defaults_applied

      # @return [Hash{Symbol => Integer}, nil] digests of the Array and Hash
      #   props the parent passed at its last render
      private attr_accessor :prop_digests
    end
  end
end
