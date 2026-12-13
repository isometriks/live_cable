# frozen_string_literal: true

module Live
  class KeptBoard < LiveCable::Component
    reactive :rows, -> { [{ 'id' => 1, 'title' => 'one' }, { 'id' => 2, 'title' => 'two' }] }
    reactive :title, -> { 'Board' }
    reactive :highlight, -> { false }, shared: true
    reactive :tally, -> { 0 }, shared: true

    actions :retitle, :rename, :replace, :drop_first, :restore_first, :highlight_and_retitle, :retitle_and_tally

    def retitle = self.title += '!'

    def rename = rows[1]['title'] = 'TWO'

    def replace = rows[1] = { 'id' => 2, 'title' => 'new two' }

    def drop_first = rows.shift

    def restore_first = rows.unshift({ 'id' => 1, 'title' => 'one again' })

    def highlight_and_retitle
      self.highlight = true
      retitle
    end

    def retitle_and_tally
      self.tally += 1
      retitle
    end
  end
end
