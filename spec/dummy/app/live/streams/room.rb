# frozen_string_literal: true

module Live
  module Streams
    class Room < LiveCable::Component
      reactive :heading, -> { 'Room' }
      reactive :topic, -> { 'general' }

      actions :retitle, :retopic

      # @param params [ActionController::Parameters]
      # @return [void]
      def retitle(params) = self.heading = params[:heading]

      # @param params [ActionController::Parameters]
      # @return [void]
      def retopic(params) = self.topic = params[:topic]
    end
  end
end
