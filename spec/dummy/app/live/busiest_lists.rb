# frozen_string_literal: true

module Live
  class BusiestLists < LiveCable::Component
    reactive_query :lists, -> { Chore.select('list, COUNT(*) AS n').group(:list).order('n DESC, list').limit(3) }
  end
end
