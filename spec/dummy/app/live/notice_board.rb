# frozen_string_literal: true

module Live
  # Shows a shared notice once: its after_render clears it for the next render
  class NoticeBoard < LiveCable::Component
    reactive :notice, shared: true
    reactive :count, -> { 0 }

    actions :save, :bump

    after_render { self.notice = nil if notice }

    # @return [void]
    def save
      self.notice = 'Saved'
    end

    # @return [void]
    def bump
      self.count += 1
    end
  end
end
