# frozen_string_literal: true

module Live
  # A Flash whose template is plain .html.erb
  class PlainFlash < LiveCable::Component
    reactive :message

    after_render { self.message = nil if message }
  end
end
