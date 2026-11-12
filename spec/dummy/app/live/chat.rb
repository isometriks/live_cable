# frozen_string_literal: true

module Live
  # A chat whose messages are a collection stream: the server keeps none of
  # them, and each broadcast sends the page one row
  class Chat < LiveCable::Component
    reactive :room_name, -> { 'Lobby' }
    reactive :expanded, -> { true }

    stream :messages, -> { ChatStore.all }, dom_id: ->(message) { message_key(message.id) }

    actions :toggle, :rename, :like

    after_connect do
      stream_from(ChatStore::CHANNEL, coder: ActiveSupport::JSON) { |payload| receive(payload) }
    end

    # @return [void]
    def toggle = self.expanded = !expanded

    # @param params [ActionController::Parameters]
    # @return [void]
    def rename(params) = self.room_name = params[:name].to_s

    # @param params [ActionController::Parameters]
    # @return [void]
    def like(params)
      message = ChatStore.like(params[:id])
      stream_update(:messages, message) if message
    end

    private

    # @param id [Integer]
    # @return [String]
    def message_key(id) = "message-#{id}"

    # @param payload [Hash{String=>Object}] { "event" =>, "id" => }
    # @return [void]
    def receive(payload)
      return stream_delete(:messages, message_key(payload['id'])) if payload['event'] == 'deleted'

      message = ChatStore.find(payload['id']) or return
      payload['event'] == 'created' ? stream_insert(:messages, message) : stream_update(:messages, message)
    end
  end
end
