# frozen_string_literal: true

module Live
  class PlainErbHost < LiveCable::Component
    reactive :title, -> { 'a' }

    actions :retitle

    def retitle
      self.title += '!'
    end
  end
end
