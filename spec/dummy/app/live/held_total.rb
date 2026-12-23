# frozen_string_literal: true

module Live
  # Halted by something outside its own state, so nothing it holds changes when that lifts
  class HeldTotal < LiveCable::Component
    cattr_accessor :held, default: false

    reactive :total, -> { 0 }, shared: true

    actions :bump, :noop

    before_render { throw :abort if held }

    def bump
      self.total += 1
    end

    def noop; end
  end
end
