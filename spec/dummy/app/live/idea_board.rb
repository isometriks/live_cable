# frozen_string_literal: true

module Live
  # Ideas to vote on and add to, beside an inline search child, so that most
  # replies to the board only change rows of its keyed list
  class IdeaBoard < LiveCable::Component
    reactive :ideas, lambda {
      [{ 'id' => 1, 'title' => 'First', 'votes' => 1 }, { 'id' => 2, 'title' => 'Second', 'votes' => 1 }]
    }
    reactive :next_id, -> { 3 }

    actions :upvote, :add

    def upvote(params)
      sleep 0.4
      ideas.find { |idea| idea['id'] == params[:id].to_i }['votes'] += 1
    end

    def add(params)
      ideas << { 'id' => next_id, 'title' => params[:title].to_s, 'votes' => 0 }
      self.next_id += 1
    end
  end
end
