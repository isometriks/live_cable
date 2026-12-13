# frozen_string_literal: true

module Live
  # A list whose loop body is only a live(...) call, so its rows are keyed by
  # the child components they render
  class CardStack < LiveCable::Component
    reactive :cards, -> { [{ id: 1, title: 'One' }, { id: 2, title: 'Two' }, { id: 3, title: 'Three' }] }
    reactive :next_id, -> { 4 }

    actions :prepend, :rotate, :drop_first, :rename_first

    def prepend
      cards.unshift({ id: next_id, title: "Card #{next_id}" })
      self.next_id += 1
    end

    def rotate
      cards.push(cards.shift)
    end

    def drop_first
      cards.shift
    end

    def rename_first
      cards[0][:title] += '!'
    end
  end
end
