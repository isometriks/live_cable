# frozen_string_literal: true

module Live
  class ClosingPanel < LiveCable::Component
    reactive :open, -> { true }, shared: true
    reactive :saves, -> { 0 }

    actions :close, :save_and_close

    def close
      self.open = false
    end

    def save_and_close
      self.saves += 1
      close
    end
  end
end
