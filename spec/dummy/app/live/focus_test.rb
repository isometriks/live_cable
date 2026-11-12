# frozen_string_literal: true

module Live
  class FocusTest < LiveCable::Component
    reactive :editing, -> { false }

    actions :edit

    # @return [void]
    def edit = self.editing = true
  end
end
