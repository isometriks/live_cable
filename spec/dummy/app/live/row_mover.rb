# frozen_string_literal: true

module Live
  # Keyed rows holding a field and an iframe, which a rotation moves
  class RowMover < LiveCable::Component
    reactive :rows, -> { [1, 2, 3] }

    actions :rotate

    def rotate
      rows.push(rows.shift)
    end
  end
end
