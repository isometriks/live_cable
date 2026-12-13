# frozen_string_literal: true

module Live
  class KeptVariant < LiveCable::Component
    compound

    class_attribute :mode, default: 'first'

    def variant = self.class.mode
  end
end
