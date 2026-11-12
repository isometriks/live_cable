# frozen_string_literal: true

module Live
  # Reads a shared topic and counts its renders
  class TopicReader < LiveCable::Component
    cattr_accessor :renders, default: 0

    reactive :topic, -> { 'none' }, shared: true

    actions :retopic, :noop

    before_render { self.class.renders += 1 }

    # @return [void]
    def retopic
      self.topic = 'Lunch'
    end

    # @return [void]
    def noop; end
  end
end
