# frozen_string_literal: true

module Live
  class Counter
    class Deep < LiveCable::Component
      reactive :count, -> { 0 }
    end
  end
end
