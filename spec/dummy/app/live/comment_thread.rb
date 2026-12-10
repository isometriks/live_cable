# frozen_string_literal: true

module Live
  # A comment thread whose form the server does not bind
  class CommentThread < LiveCable::Component
    reactive :key, -> { '' }
    reactive :posts, -> { 0 }

    actions :post

    def post(_params)
      sleep 0.3
      self.posts += 1
    end
  end
end
