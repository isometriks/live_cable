# frozen_string_literal: true

module Live
  class RecordList < LiveCable::Component
    reactive :todos, -> { RecordTodo.order(:id).to_a }

    actions :finish_first, :pass_fresh_first

    def finish_first
      todos.first.reload.update!(done: true)
    end

    def pass_fresh_first
      todos[0] = RecordTodo.find(todos.first.id).tap { |todo| todo.done = true }
    end
  end
end
