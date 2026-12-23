# frozen_string_literal: true

module Live
  class NotePad < LiveCable::Component
    reactive :notes, -> { %w[milk eggs] }

    actions :remove

    # @param params [ActionController::Parameters]
    # @return [void]
    def remove(params)
      notes.delete(params[:note])
    end
  end
end
