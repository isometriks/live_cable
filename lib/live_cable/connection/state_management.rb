# frozen_string_literal: true

module LiveCable
  class Connection
    module StateManagement
      extend ActiveSupport::Concern

      NONE = [].freeze
      private_constant :NONE

      def get(container_name, component, variable, initial_value)
        container = containers[container_name]

        return container[variable] if container.key?(variable)

        container[variable] = process_initial_value(component, initial_value)
        container[variable]
      end

      def set(container_name, variable, value)
        dirty(container_name, variable)
        store(container_name, variable, value)
      end

      # @param container_name [String] a live id or the shared container's name
      # @param variable [Symbol]
      # @param value [Object]
      # @return [Object] the value
      def store(container_name, variable, value)
        containers[container_name][variable] = value
      end

      def dirty(container_name, *variables)
        containers[container_name].mark_dirty(*variables)
      end

      # @api private
      # @param component [LiveCable::Component]
      # @return [Array(Array<Symbol>, Array<Symbol>), nil] the names no render
      #   has shipped yet: in the component's own container, and the shared
      #   ones it reads; nil when there are none
      def pending_changes(component)
        own = containers.fetch(component.live_id, nil)&.changeset || NONE
        shared = shared_pending(component)
        return if own.empty? && shared.empty?

        [own, shared]
      end

      # @api private
      # @param component [LiveCable::Component]
      # @param changes [Array(Array<Symbol>, Array<Symbol>)] what a render of
      #   the component shipped, from #pending_changes
      # @return [void]
      def consume(component, changes)
        own, shared = changes
        containers.fetch(component.live_id, nil)&.consume(own) unless own.empty?
        shipped_shared[component.live_id].merge(shared) unless shared.empty?
      end

      # @api private
      # @return [Array<Symbol>] the shared names no render has shipped yet
      def shared_changeset
        containers.fetch(SHARED_CONTAINER, nil)&.changeset || NONE
      end

      # @api private
      # @return [Integer] the shared container's mark count, for #keep_shared_writes
      def shared_marks
        containers.fetch(SHARED_CONTAINER, nil)&.marks || 0
      end

      # @api private
      # Keeps pending the shared names marked since a render ended, as by its
      # after_render callbacks, so the cycle's settle doesn't consume them
      # unsent.
      #
      # @param rendered [Integer] #shared_marks when the render ended
      # @return [void]
      def keep_shared_writes(rendered)
        written = containers.fetch(SHARED_CONTAINER, nil)&.marked_since(rendered)
        written_after_render.merge(written) if written.present?
      end

      # @param component [LiveCable::Component]
      # @return [Array<Symbol>] what its next render diffs against: its own
      #   pending names and the shared ones it reads
      def changeset_for(component)
        changeset = containers[component.live_id].changeset
        shared = shared_pending(component)
        changeset |= shared unless shared.empty?
        return changeset if changeset.empty?

        changeset | component.shared_variables
      end

      private

      # @param component [LiveCable::Component]
      # @return [Array<Symbol>] the shared names it reads that no render has shipped yet
      def shared_pending(component)
        names = component.shared_reactive_variables
        return NONE if names.empty?

        pending = shared_changeset
        pending.empty? ? NONE : names & pending
      end

      # Consumes shared names the cycle's renders shipped. A sharer that didn't
      # render them, or whose render a callback halted, keeps them in its own
      # changeset, so it renders them later.
      #
      # @param snapshot [Array<Symbol>] the shared names pending when the renders started
      # @param failed [Set<LiveCable::Component>] those an error replaced, compared by identity
      # @return [void]
      def settle_shared(snapshot, failed)
        shipped = shipped_shared
        self.shipped_shared = nil
        written = written_after_render
        self.written_after_render = nil
        pending = shared_changeset
        return if pending.empty?

        components.each_value do |component|
          next if failed.include?(component)

          names = (component.shared_reactive_variables & snapshot) - shipped[component.live_id].to_a
          containers[component.live_id].mark_dirty(*names) if names.any?
        end

        # Marked during the renders, as in before_render: settled once every sharer shipped it
        marked = (pending - snapshot).select do |name|
          components.each_value.all? do |component|
            component.shared_reactive_variables.exclude?(name) || shipped[component.live_id].include?(name)
          end
        end

        containers[SHARED_CONTAINER].consume((snapshot | marked) - written.to_a)
      end

      # @return [Hash{String => Set<Symbol>}] the shared names each component's
      #   renders shipped since the last settle, by live id
      def shipped_shared
        @shipped_shared ||= Hash.new { |shipped, live_id| shipped[live_id] = Set.new }
      end

      # @return [Hash{String => Set<Symbol>}, nil]
      attr_writer :shipped_shared

      # @return [Set<Symbol>] the shared names render callbacks wrote after
      #   their render since the last settle, from #keep_shared_writes
      def written_after_render
        @written_after_render ||= Set.new
      end

      # @return [Set<Symbol>, nil]
      attr_writer :written_after_render

      # @param component [LiveCable::Component]
      # @param initial_value [Proc, nil]
      # @return [Object, nil] The default, given the component when it takes a positional argument
      def process_initial_value(component, initial_value)
        return if initial_value.nil?

        LiveCable.call_default(initial_value, component)
      end
    end
  end
end
