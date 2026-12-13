# frozen_string_literal: true

module Live
  class StackCard < LiveCable::Component
    reactive :card, -> { {} }
    reactive :bumps, -> { 0 }

    actions :bump

    def bump
      self.bumps += 1
    end
  end
end
