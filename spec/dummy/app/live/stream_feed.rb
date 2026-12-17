# frozen_string_literal: true

module Live
  class StreamFeed < LiveCable::Component
    reactive :title, -> { 'Feed' }

    stream :messages

    actions :rename

    # @param params [ActionController::Parameters]
    # @return [void]
    def rename(params)
      self.title = params[:title]
    end

    # @return [String]
    def heading = title
  end
end
