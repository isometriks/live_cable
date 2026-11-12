# frozen_string_literal: true

module Live
  # Reads a shared topic; its after_render counts its renders in another
  # shared variable, so it writes on every render
  class TopicViewCounter < LiveCable::Component
    reactive :topic, -> { 'none' }, shared: true
    reactive :views, -> { 0 }, shared: true

    actions :noop

    after_render { self.views += 1 }

    # @return [void]
    def noop; end
  end
end
