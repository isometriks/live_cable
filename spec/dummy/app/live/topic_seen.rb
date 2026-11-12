# frozen_string_literal: true

module Live
  # Reads a shared topic; its after_render writes another shared variable
  # on its first render only
  class TopicSeen < LiveCable::Component
    reactive :topic, -> { 'none' }, shared: true
    reactive :seen, -> { false }, shared: true

    actions :noop

    after_render { self.seen = true unless seen }

    # @return [void]
    def noop; end
  end
end
