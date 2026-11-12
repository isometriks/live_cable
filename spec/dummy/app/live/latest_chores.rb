# frozen_string_literal: true

module Live
  class LatestChores < LiveCable::Component
    reactive_query :latest, -> { Chore.order(id: :desc).limit(2) }

    actions :remove

    def remove(params)
      Chore.find_by!(name: params[:name]).destroy!
      refresh(:latest)
    end
  end
end
