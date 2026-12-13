# frozen_string_literal: true

module Live
  # A kanban board: two columns, each a loop whose body is only a live(...)
  # call, so finishing a card moves its child from one loop to the other
  class CardBoard < LiveCable::Component
    reactive :todo, -> { [{ id: 1, title: 'One' }, { id: 2, title: 'Two' }] }
    reactive :done, -> { [{ id: 3, title: 'Three' }] }

    actions :finish

    # @param params [ActionController::Parameters]
    # @return [void]
    def finish(params)
      card = todo.find { |each| each[:id] == params[:id].to_i }
      todo.delete(card)
      done << card
    end
  end
end
