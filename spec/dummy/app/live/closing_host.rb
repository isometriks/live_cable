# frozen_string_literal: true

module Live
  class ClosingHost < LiveCable::Component
    reactive :open, -> { true }, shared: true
  end
end
