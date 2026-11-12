# frozen_string_literal: true

require 'action_view/renderer/collection_renderer'

module LiveCable
  module Rendering
    # Base class for partial renderers with common functionality
    class PartialRenderer
      # The Kernel and Object names the template calls, which never reach
      # method_missing. The renderer's respond_to? already checks the
      # component and the view context.
      #
      # @return [Array<Symbol>]
      def self.shadowed_names
        @shadowed_names ||= begin
          names = metadata.compact.flat_map { |part| part[:component_method_calls] || [] }
          names = (names + row_method_calls).uniq
          names.select { |name| Object.method_defined?(name) || Object.private_method_defined?(name) } - [:respond_to?]
        end
      end

      # @return [LiveCable::Component]
      attr_reader :component

      def initialize(component, parts, view_context, virtual_path = nil, template = nil)
        @component = component
        @parts = parts
        @view_context = view_context
        @virtual_path = virtual_path
        @template = template
        bind_shadowed_names
      end

      def render_changes(changes = :all)
        # No changes, different from :all (:all means render all)
        # Return an array of nils
        if changes == []
          return Array.new(@parts.size, nil)
        end

        @locals = {}
        @dirty_locals = Set.new  # Track which locals were recomputed this render
        @method_deps_cache = {}  # Cache method dependency expansion for this render cycle
        @view_context.with_live_cable_virtual_path(@virtual_path) do
          @view_context.with_current_template(@template) do
            @parts.each_with_index.with_object([]) do |item, acc|
              part, index = item
              result = @view_context.render_part(index) { __send__("render_part_#{index}", changes) }
              acc << result unless part[0] == :code
            end
          end
        end
      rescue StandardError, ScriptError => e
        self.class.partial.rewrite_backtrace(e)
        raise
      end

      # Pass through renders to the view context, otherwise method_missing will pass
      # to the component instead since it also has a render method
      def render(...)
        @view_context.render(...)
      end

      def mark_locals_dirty(locals)
        locals.each { |local| @dirty_locals << local }
      end

      # Expand component.method_name calls to their transitive dependencies
      # Results are cached per render cycle to avoid redundant analysis
      # @param method_names [Array<Symbol>] Method names called on component
      # @return [Array<Symbol>] Reactive variables these methods depend on
      def expand_component_method_dependencies(method_names)
        return [] if method_names.empty?

        # Use cache key based on the sorted method names array
        cache_key = method_names.sort

        # Return cached result if available
        return @method_deps_cache[cache_key] if @method_deps_cache.key?(cache_key)

        # Get the analyzer for the component class
        analyzer = component.class.method_dependencies_analyzer

        expanded = []
        method_names.each do |method_name|
          # Get transitive dependencies for this method
          deps = analyzer.expanded_dependencies(method_name)
          expanded.concat(deps.to_a)
        end

        # Cache and return the result
        @method_deps_cache[cache_key] = expanded.uniq
      end

      # Check if this part should be skipped based on its dependencies
      # @param changes [Symbol|Array] Changed variables, :all, or :dynamic
      # @param component_dependencies [Array<Symbol>] Direct component dependencies
      # @param component_method_calls [Array<Symbol>] Component methods called
      # @param local_dependencies [Array<Symbol>] Local variable dependencies
      # @return [Boolean] true if the part should be skipped
      def should_skip_part?(changes, component_dependencies, component_method_calls, local_dependencies)
        # Always render on initial render (all parts)
        return false if changes == :all

        # Always render on template switch (all dynamic parts must render)
        return false if changes == :dynamic

        return false if component_method_calls.any? && !component.class.method_dependencies_analyzer.analyzable?

        # Expand component.method_name calls to their transitive dependencies
        expanded_deps = expand_component_method_dependencies(component_method_calls)
        all_component_deps = component_dependencies | expanded_deps

        # Render if any component dependencies changed
        return false if changes.intersect?(all_component_deps)

        # Render if any local dependencies are dirty
        return false if @dirty_locals.intersect?(local_dependencies)

        # Otherwise, skip rendering this part
        true
      end

      def method_missing(method, ...)
        return call_component(method, ...) if component.respond_to?(method)
        return @view_context.public_send(method, ...) if @view_context.respond_to?(method)

        stream_read_as_list!(...) if method == :stream

        super
      end

      def respond_to_missing?(method, _include_private = false)
        component.respond_to?(method) || @view_context.respond_to?(method)
      end

      private

      # `stream(:messages).each` in a template, where nothing answers to
      # `stream`: a stream holds no rows to read.
      #
      # @param name [Object] The first argument
      # @raise [LiveCable::Error] when it's a Symbol
      # @return [void]
      def stream_read_as_list!(name = nil, *, **)
        return unless name.is_a?(Symbol)

        raise LiveCable::Error, "`stream(:#{name})` reads collection stream :#{name} as a list, but a stream " \
                                "holds no rows. Render it with <%= live_stream_for :#{name} do |row| %>…<% end %> " \
                                "inside an element with live-stream=\"#{name}\""
      end

      def with_buffer(&)
        @output_buffer = ViewBuffer.new(@view_context)

        @view_context.with_output_buffer(ActionView::OutputBuffer.new, &).to_s
      end

      # Runs a tree part's code and returns the node it builds. The code
      # writes nothing to the buffer itself; the buffer is only there so a
      # helper that writes to it (concat, safe_concat) cannot reach the
      # template's own output.
      #
      # @yieldreturn [Hash{String => Object}] The node
      # @return [Hash{String => Object}] The node
      def render_tree
        node = nil
        stray = with_buffer { node = yield }

        unless stray.empty?
          LiveCable.warn_once(
            "[LiveCable] #{component.class.name} wrote to the output buffer from a non-output tag inside " \
            'a control block; that output is dropped. Use an output tag (<%= %>) instead.'
          )
        end

        node
      end

      # A value inside a tree part, escaped the way <%= %> would escape it.
      #
      # @param value [Object]
      # @return [String]
      def __lc_esc(value)
        return '' if value.nil?

        value = value.to_s
        value.html_safe? ? String.new(value) : ERB::Util.unwrapped_html_escape(value)
      end

      # A value inside a tree part, as <%== %> would write it.
      #
      # @param value [Object]
      # @return [String]
      def __lc_raw(value)
        value.nil? ? '' : String.new(value.to_s)
      end

      # A construct inside a tree part that is kept as one HTML value.
      #
      # @yield Writes the construct to the buffer
      # @return [String]
      def __lc_capture(&)
        String.new(with_buffer(&))
      end

      # A collection stream's node (see Streams). Streams can't be declared
      # yet, so every name is unknown.
      #
      # @param name [Symbol]
      # @param _scope [Integer] The row's scope
      # @return [Hash]
      def __lc_stream(name, _scope)
        raise LiveCable::Error, "#{component.class.name} has no stream :#{name}"
      end

      # An inlined live partial (see LivePartials). Its block takes
      # local_assigns and the locals as keywords.
      #
      # @param virtual_path [String] The partial's virtual path, for t('.key')
      # @param locals [Hash{Symbol=>Object}] The locals passed at the call site
      # @yield [local_assigns, **locals] The partial's code
      # @return [Object] What the block returns
      def __lc_partial(virtual_path, locals)
        @view_context.with_live_cable_virtual_path(virtual_path) { yield(locals, **locals) }
      end

      # A live partial rendered with collection:, once per item.
      #
      # @param virtual_path [String] The partial's virtual path, for t('.key')
      # @param collection [Enumerable, Object] The items
      # @param as [Symbol] The local each item is bound to
      # @param locals [Hash{Symbol=>Object}] The locals passed at the call site
      # @param implicit [Array<Symbol>] The counter and iteration locals the partial takes
      # @yield [local_assigns, **locals] The partial's code, once per item
      # @return [nil]
      def __lc_partial_collection(virtual_path, collection, as, locals, implicit)
        items = collection.respond_to?(:to_ary) ? collection.to_ary : Array(collection)
        iteration = ActionView::PartialIteration.new(items.size)

        items.each do |item|
          assigns = locals.merge(as => item)
          assigns[:"#{as}_counter"] = iteration.index if implicit.include?(:"#{as}_counter")
          assigns[:"#{as}_iteration"] = iteration if implicit.include?(:"#{as}_iteration")

          @view_context.with_live_cable_virtual_path(virtual_path) { yield(assigns, **assigns) }
          iteration.iterate!
        end

        nil
      end

      def store_local(name, value)
        @locals[name] = value
      end

      def call_component(name, ...)
        @view_context.live_cable_unwrap(component.public_send(name, ...))
      end

      # Kernel and Object names never reach method_missing. Bind the ones the component
      # or view context define themselves; a wrapper falling back to Kernel breaks lambda.
      #
      # @return [void]
      def bind_shadowed_names
        self.class.shadowed_names.each do |name|
          target = [component, @view_context].find do |object|
            if Object.private_method_defined?(name)
              object.respond_to?(name)
            else
              object.class.public_method_defined?(name) &&
                object.class.instance_method(name).owner != Object.instance_method(name).owner
            end
          end
          next unless target

          define_singleton_method(name) do |*args, **kwargs, &block|
            next call_component(name, *args, **kwargs, &block) if target.equal?(component)

            target.public_send(name, *args, **kwargs, &block)
          end
        end
      end
    end
  end
end
