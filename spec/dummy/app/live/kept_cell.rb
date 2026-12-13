# frozen_string_literal: true

module Live
  class KeptCell < LiveCable::Component
    reactive :row, -> { { 'id' => 0, 'title' => 'framed' } }
    reactive :highlight, -> { false }, shared: true
    reactive :clicks, -> { 0 }

    actions :click

    attr_reader :render_count

    before_render { @render_count = (@render_count || 0) + 1 }

    def click = self.clicks += 1
  end
end
