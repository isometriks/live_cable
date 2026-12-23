# frozen_string_literal: true

module Live
  class PlainShelf < LiveCable::Component
    reactive :title, -> { 'a' }
    reactive :open, -> { true }

    actions :retitle, :close

    def retitle
      self.title += '!'
    end

    def close
      self.open = false
    end
  end
end
