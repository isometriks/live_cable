# frozen_string_literal: true

module Live
  class LpBoom < LiveCable::Component
    reactive :mode, -> {}
    reactive :items, -> { %w[a b c] }

    actions :explode

    # @param params [ActionController::Parameters]
    # @return [void]
    def explode(params)
      self.mode = params[:at]
    end
  end
end
