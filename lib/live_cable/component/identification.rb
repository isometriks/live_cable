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

      def live_id
        self.class.component_id(id)
      end
    end
  end
end
