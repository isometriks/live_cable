# frozen_string_literal: true

module Live
  class NotePad < LiveCable::Component
    reactive :notes, -> { %w[milk eggs] }

    reactive :closed, -> { false }

    actions :add, :remove, :reopen

    # @param params [ActionController::Parameters]
    # @return [void]
    def add(params)
      notes << params[:note]
      self.closed = params[:then] == 'close'
    end

    # @return [void]
    def reopen
      self.closed = false
    end

    # @param params [ActionController::Parameters]
    # @return [void]
    def remove(params)
      notes.delete(params[:note])
    end
  end
end
