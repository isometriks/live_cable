# frozen_string_literal: true

module Live
  module Streams
    # Each row's form and the composer have a field with the same id, as Rails' default ids do
    class Composer < LiveCable::Component
      reactive :composing, -> { false }

      stream :messages, -> { [1, 2] }, dom_id: ->(id) { "message-#{id}" }

      actions :toggle

      # @return [void]
      def toggle = self.composing = !composing
    end
  end
end
