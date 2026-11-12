# frozen_string_literal: true

module Live
  class ChoreCounts < LiveCable::Component
    reactive_query :counts, -> { Chore.group(:list).order(:list) }, &:count

    actions :add

    def add(params)
      Chore.create!(list: params[:list], name: 'new')
      refresh(:counts)
    end
  end
end
