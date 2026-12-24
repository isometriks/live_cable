# frozen_string_literal: true

module Live
  class FilterBar < LiveCable::Component
    reactive :query, -> { '' }, writable: true
    reactive :sort, -> { 'name' }, writable: true
    reactive :page, -> { 3 }
    reactive :calls, -> { [] }

    actions :clear

    after_reactive :tidy_query, only: :query
    after_reactive(only: %i[query sort]) { self.page = 1 }
    after_reactive :note, unless: -> { query == 'quiet' }

    def clear
      self.query = ''
    end

    private

    # Writes the variable it runs for, which must not run it again
    def tidy_query
      calls << 'tidy'
      self.query = query.strip
    end

    def note
      calls << "note #{current_dispatch.name}"
    end
  end
end
