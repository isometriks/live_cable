# frozen_string_literal: true

module LiveCable
  class Connection
    module Messaging
      extend ActiveSupport::Concern

      def receive(component, data)
        synchronize do
          return unless data['messages'].present? && component.live_connection.equal?(self)

          @reply_to = component
          @carried = Set.new

          begin
            @running_batch = true
            # A failed message has replaced the component with its error, so the rest has nothing to act on
            data['messages'].each do |message|
              break unless action(component, message)
              break unless component.live_connection.equal?(self)
            end
          ensure
            @running_batch = false
          end

          broadcast_changeset

          # Guarantee exactly one reply per message batch so the client can
          # clear its loading state: the component's own render, an _error,
          # or this
          component.broadcast_ack(rendered: @carried.include?(component.live_id)) if take_reply(component)
        ensure
          @reply_to = nil
          @carried = nil
        end
      end

      # Notes the children a frame sent during a message batch rendered inline
      #
      # @param children [Hash{String => Hash}, nil] the frame's c
      def carried(children)
        @carried&.merge(children.keys) if children
      end

      # @return [Boolean] whether the component sent the message batch being
      #   processed and no frame has answered it yet
      def awaiting_reply?(component)
        @reply_to.equal?(component)
      end

      # @param rendering [Boolean] a render, which answers the batch only once all of it has run
      # @return [Boolean] true, once, for the frame that answers the message
      #   batch the component sent; never while one of its messages still runs
      def take_reply(component, rendering: false)
        return false if rendering && running_batch
        return false unless component && @reply_to.equal?(component) && !component.current_dispatch

        @reply_to = nil
        true
      end

      # @return [Boolean] true when the message was processed (including one a
      #   before_dispatch callback halted, or whose error the component's
      #   rescue_from took), false when an _error was broadcast in its place
      def action(component, data)
        return true unless data['_action']

        dispatch = Dispatch.from_message(data)
        ensure_exposed(component, dispatch)
        component.perform_dispatch(dispatch)

        true
      rescue LiveCable::Forbidden => e
        handle_error(component, e, dispatch:)
        false
      rescue StandardError, ScriptError => e
        rescue_error(component, e, dispatch:)
      end

      private

      # @return [Boolean] whether a message batch is still running its messages
      attr_reader :running_batch

      def ensure_exposed(component, dispatch)
        if dispatch.reactive?
          return if component.class.client_writable?(dispatch.name)

          raise LiveCable::Forbidden, "Non-writable reactive variable: #{dispatch.printable_name}"
        end

        return if component.class.exposes_action?(dispatch.name)

        raise LiveCable::Forbidden, "Unauthorized action: #{dispatch.printable_name}"
      end
    end
  end
end
