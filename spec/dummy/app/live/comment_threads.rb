# frozen_string_literal: true

module Live
  # A list of comment threads, each an inline child, that the parent can reverse
  class CommentThreads < LiveCable::Component
    reactive :order, -> { %w[a b c] }

    actions :reverse

    def reverse
      sleep 0.6
      self.order = order.to_a.reverse
    end
  end
end
