# frozen_string_literal: true

module Live
  class HelperNote < LiveCable::Component
    reactive :on, -> { false }

    actions :toggle

    def toggle
      self.on = !on
    end
  end
end
