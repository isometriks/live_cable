# frozen_string_literal: true

module Live
  # Keyed rows inside tag helpers, a form_with in a helper's branch, and a
  # live partial rendered in a helper's loop
  class HelperRows < LiveCable::Component
    reactive :rows, -> { [1, 2, 3] }
    reactive :tone, -> { 'plain' }
    reactive :show_form, -> { true }

    actions :rotate, :add, :shade, :toggle_form

    def rotate
      rows.push(rows.shift)
    end

    def add
      rows.push(rows.max + 1)
    end

    def shade
      self.tone = 'dark'
    end

    def toggle_form
      self.show_form = !show_form
    end
  end
end
