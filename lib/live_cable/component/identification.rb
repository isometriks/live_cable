# frozen_string_literal: true

module LiveCable
  class Component
    module Identification
      extend ActiveSupport::Concern

      class_methods do
        # @return [String]
        def component_string
          @component_string ||= name.underscore.delete_prefix('live/').freeze
        end

        def component_id(id)
          "#{component_string}/#{id}"
        end

        def resolve_id(id)
          id.respond_to?(:to_key) ? ActionView::RecordIdentifier.dom_id(id) : id
        end
      end

      # @return [String] identifies the component on its connection; built once, as it's read on every render
      def live_id
        # Public and lazy, against the reader rule: set in initialize, it would fail for an unnamed component class
        @live_id ||= self.class.component_id(id).freeze
      end
    end
  end
end
