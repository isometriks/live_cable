# frozen_string_literal: true

module Live
  module Streams
    class OwnIds < LiveCable::Component
      stream :messages, -> { ChatMessage.recent }

      # @return [String]
      def prefix = 'Said:'
    end
  end
end
