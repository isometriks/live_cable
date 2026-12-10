# frozen_string_literal: true

module Live
  # A list whose rows each hold a form with a hidden field named id
  class RowForms < LiveCable::Component
    reactive :labels, -> { %w[a b c] }

    actions :rename

    def rename(params)
      labels[params[:id].to_i - 1] = params[:label]
    end
  end
end
