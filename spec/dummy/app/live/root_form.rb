# frozen_string_literal: true

module Live
  class RootForm < LiveCable::Component
    reactive :saved
    reactive :sizes, -> { false }

    actions :save

    def save(params)
      self.saved = params.to_unsafe_h
    end
  end
end
