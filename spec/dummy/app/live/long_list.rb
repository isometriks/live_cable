# frozen_string_literal: true

module Live
  # Rows short enough that the first pages don't fill a screen
  class LongList < LiveCable::Component
    PAGE = 5
    TOTAL = 60

    reactive :shown, -> { PAGE }
    reactive :loads, -> { 0 }

    actions :load_more

    # @return [Boolean]
    def more? = shown < TOTAL

    # @return [void]
    def load_more
      self.loads += 1
      self.shown += PAGE
    end
  end
end
