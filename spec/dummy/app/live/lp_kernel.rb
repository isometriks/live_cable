# frozen_string_literal: true

module Live
  class LpKernel < LiveCable::Component
    reactive :display, -> { 'compact' }

    actions :expand

    def expand
      self.display = 'full'
    end

    def test
      'from the component'
    end
  end
end
