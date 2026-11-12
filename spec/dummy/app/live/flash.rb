# frozen_string_literal: true

module Live
  # Shows a message once: its after_render clears it for the next render
  class Flash < LiveCable::Component
    reactive :message

    after_render { self.message = nil if message }
  end
end
