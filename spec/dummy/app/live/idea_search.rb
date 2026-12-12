# frozen_string_literal: true

module Live
  # A search box the template renders no value for
  class IdeaSearch < LiveCable::Component
    reactive :query, -> { '' }, writable: true
  end
end
