# frozen_string_literal: true

module Live
  # Keeps the params each submission arrived with
  class OrderForm < LiveCable::Component
    reactive :received, -> { {} }

    actions :save, :search

    # @param params [ActionController::Parameters]
    # @return [void]
    def save(params)
      self.received = params.to_unsafe_h
    end
  end
end
