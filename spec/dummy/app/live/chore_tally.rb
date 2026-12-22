# frozen_string_literal: true

module Live
  class ChoreTally < LiveCable::Component
    reactive :total, -> { 0 }

    reactive_query :chores, -> { Chore.where(list: 'home') }

    before_render { self.total = chores.size }
    after_connect { stream_from('chores') { refresh(:chores) } }
  end
end
