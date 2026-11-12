# frozen_string_literal: true

module Live
  # Renders a Flash, a PlainFlash and a NoticeBoard inline once shown
  class FlashHost < LiveCable::Component
    reactive :title, -> { 'Board' }
    reactive :visible, -> { false }
    reactive :notice, shared: true

    actions :retitle, :show, :save

    # @return [void]
    def retitle
      self.title += '!'
    end

    # @return [void]
    def show
      self.visible = true
    end

    # @return [void]
    def save
      self.notice = 'Saved'
      show
    end
  end
end
