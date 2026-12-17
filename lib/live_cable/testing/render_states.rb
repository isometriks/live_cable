# frozen_string_literal: true

module LiveCable
  module Testing
    # What the client holds for each component on one connection, by live id,
    # as the client keeps a component state per live id. Frames are applied
    # in the order they were sent, when a test reads what is rendered.
    #
    # @api private
    class RenderStates
      def initialize
        @states = {}
        @pending = []
      end

      # @param live_id [String]
      # @return [LiveCable::Testing::RenderState] the component's state, as of the frames applied so far
      def state(live_id)
        states[live_id] ||= RenderState.new(self)
      end

      # @param state [LiveCable::Testing::RenderState]
      # @param refresh [Hash] a _refresh payload sent for the state's component
      # @return [void]
      def queue(state, refresh)
        pending << [state, refresh]
      end

      # @param live_id [String]
      # @return [String] the component's HTML after every frame sent so far
      def html(live_id)
        flush
        state(live_id).html
      end

      # @param live_id [String]
      # @param template_hash [String] The h of the template's renders
      # @param stream [LiveCable::Rendering::Streams::Stream]
      # @return [Array<String>] the keys of the stream's rows after every frame sent so far
      def stream_keys(live_id, template_hash, stream)
        flush
        state(live_id).stream_keys(template_hash, stream)
      end

      # Starts the component's state afresh, as for a component mounted again.
      #
      # @param live_id [String]
      # @return [LiveCable::Testing::RenderState]
      def restart(live_id)
        flush
        states.delete(live_id)
        state(live_id)
      end

      private

      # @return [Hash{String => LiveCable::Testing::RenderState}]
      attr_reader :states

      # @return [Array<Array(LiveCable::Testing::RenderState, Hash)>] frames not applied yet, oldest first
      attr_reader :pending

      # @return [void]
      def flush
        while (state, refresh = pending.shift)
          state.apply(refresh.deep_dup)
        end
      end
    end
  end
end
