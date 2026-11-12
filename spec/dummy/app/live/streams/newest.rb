# frozen_string_literal: true

module Live
  module Streams
    class Newest < LiveCable::Component
      stream :notices, -> { ChatMessage.notices.reverse }, dom_id: ->(notice) { "notice-#{notice.id}" },
        limit: 3, keep: :first
    end
  end
end
