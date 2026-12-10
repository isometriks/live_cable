# frozen_string_literal: true

module Live
  class DraftForm < LiveCable::Component
    reactive :ticks, -> { 0 }
    reactive :saved, -> { 0 }

    actions :tick, :save

    def tick
      self.ticks += 1
    end

    def save(_params)
      self.saved += 1
    end
  end
end
