# frozen_string_literal: true

module Live
  # Rows that each hold a form of their own, as button_to writes
  class RemovableRows < LiveCable::Component
    reactive :rows, -> { { 1 => 'one', 2 => 'two', 3 => 'three' } }

    actions :rename

    def rename(params)
      rows[params[:id].to_i] = params[:name]
    end
  end
end
