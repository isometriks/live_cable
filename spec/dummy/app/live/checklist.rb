# frozen_string_literal: true

module Live
  # A checklist whose markup is mostly control blocks: an empty state, a keyed
  # loop, and a branch per row. Used to exercise structured parts.
  class Checklist < LiveCable::Component
    STREAM_NAME = 'live_cable_checklist'

    reactive :todos, -> { [] }
    reactive :filter, -> { 'all' }
    reactive :next_id, -> { 1 }

    actions :add, :toggle, :rename, :remove, :show, :clear_done, :shout_and_add

    # Another tab changing the filter, so its render isn't a reply to this one
    after_connect { stream_from(STREAM_NAME, coder: ActiveSupport::JSON) { |data| self.filter = data['filter'] } }

    def add(params)
      todos.unshift({ 'id' => next_id, 'title' => params[:title].to_s, 'done' => false })
      self.next_id += 1
    end

    def toggle(params)
      todo = find(params[:id])
      todo['done'] = !todo['done']
    end

    def rename(params)
      find(params[:id])['title'] = params[:title].to_s
    end

    def remove(params)
      todos.reject! { |todo| todo['id'] == params[:id].to_i }
    end

    def show(params)
      self.filter = params[:filter].to_s
    end

    # Changes a title in place, which nothing observes, then adds a row
    def shout_and_add(params)
      find(params[:id])['title'] << '!'
      add(params)
    end

    def clear_done
      todos.reject! { |todo| todo['done'] }
    end

    def visible_todos
      case filter
      when 'active' then todos.reject { |todo| todo['done'] }
      when 'done' then todos.select { |todo| todo['done'] }
      else todos
      end
    end

    def remaining
      todos.count { |todo| !todo['done'] }
    end

    private

    def find(id)
      todos.find { |todo| todo['id'] == id.to_i }
    end
  end
end
