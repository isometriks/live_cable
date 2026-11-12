# frozen_string_literal: true

module StreamBadgeHelper
  # @param message [ChatMessage]
  # @return [ActiveSupport::SafeBuffer]
  def stream_badge(message) = live('badge', id: message.id, label: message.body)
end
