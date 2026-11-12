# frozen_string_literal: true

module LiveCable
  class Connection
    module StateManagement
      extend ActiveSupport::Concern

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

      def reset_changeset
        containers.each_value(&:reset_changeset)
      end

      def changeset_for(component)
        shared_changeset = containers[SHARED_CONTAINER]&.changeset
        container = containers[component.live_id]

        changeset = container.changeset | component.shared_reactive_variables.intersection(shared_changeset)
        return changeset if changeset.empty?

        changeset | component.shared_variables
      end

      private

      def process_initial_value(component, initial_value)
        return if initial_value.nil?

        args = []
        args << component if initial_value.arity.positive?

        initial_value.call(*args)
      end
    end
  end
end
