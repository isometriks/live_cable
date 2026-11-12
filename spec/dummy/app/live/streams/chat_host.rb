# frozen_string_literal: true

module Live
  module Streams
    class ChatHost < LiveCable::Component
      reactive :label, -> { 'Host' }

      actions :relabel

      # @return [void]
      def relabel = self.label = "#{label}!"
    end
  end
end
