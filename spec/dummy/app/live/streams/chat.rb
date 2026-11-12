# frozen_string_literal: true

module Live
  module Streams
    class Chat < LiveCable::Component
      reactive :room_name, -> { 'Lobby' }
      reactive :expanded, -> { true }
      reactive :density, -> { 'cozy' }
      reactive :draft, -> { '' }

      stream :messages, -> { ChatMessage.recent }
      stream :notices, -> { ChatMessage.notices }, dom_id: ->(notice) { "notice-#{notice.id}" }, limit: 3

      actions :toggle, :compact, :type, :add

      after_connect { stream_from('chat') { |id| stream_insert(:messages, ChatMessage.new(id:, body: 'streamed')) } }

      # @return [void]
      def toggle = self.expanded = !expanded

      # @return [void]
      def compact = self.density = 'compact'

      # @param params [ActionController::Parameters]
      # @return [void]
      def type(params) = self.draft = params[:text]

      # @param params [ActionController::Parameters]
      # @return [void]
      def add(params) = stream_insert(:messages, ChatMessage.new(id: params[:id].to_i, body: params[:body]))

      # @return [Boolean]
      def hidden? = hidden == true

      # @return [void]
      def hide_quietly = self.hidden = true

      # @return [void]
      def show_quietly = self.hidden = false

      private

      # @return [Boolean, nil] Untracked, so changing it renders nothing
      attr_accessor :hidden
    end
  end
end
