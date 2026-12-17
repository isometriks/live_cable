# frozen_string_literal: true

module Live
  module Streams
    class Paged < LiveCable::Component
      compound

      reactive :kind, -> { 'list' }

      stream :items, -> { ChatMessage.recent }

      actions :show

      # @param params [ActionController::Parameters]
      # @return [void]
      def show(params) = self.kind = params[:kind]

      # @return [String]
      def variant = kind
    end
  end
end
