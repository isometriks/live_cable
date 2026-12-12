# frozen_string_literal: true

module Live
  # A comment list whose form carries a hidden parent_id
  # that a "Reply" link sets with a script
  class CommentReplies < LiveCable::Component
    reactive :comments, -> { [{ 'id' => 1, 'body' => 'First', 'parent_id' => nil }] }
    reactive :next_id, -> { 2 }

    actions :post

    def post(params)
      parent = params[:parent_id].presence
      comments << { 'id' => next_id, 'body' => params[:body].to_s, 'parent_id' => parent&.to_i }
      self.next_id += 1
    end
  end
end
