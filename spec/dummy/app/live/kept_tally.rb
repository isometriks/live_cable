# frozen_string_literal: true

module Live
  class KeptTally < LiveCable::Component
    reactive :tally, -> { 0 }, shared: true
  end
end
