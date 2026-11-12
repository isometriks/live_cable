# frozen_string_literal: true

module LiveCable
  class Component
    module Lifecycle
      extend ActiveSupport::Concern

      included do
        extend ActiveModel::Callbacks

        define_model_callbacks :connect, :disconnect, :render
      end

      def status
        subscribed? ? 'subscribed' : 'disconnected'
      end

      def subscribed?
        @subscribed
      end

      # @api private
      # Runs the render callbacks around a render. A shared variable written
      # once the render is done, as in after_render, stays pending for the
      # next update.
      #
      # @yield the render
      # @return [Object] what run_callbacks returns
      def run_render_callbacks
        rendered = nil
        result = run_callbacks(:render) { yield.tap { rendered = live_connection&.shared_marks } }
        live_connection&.keep_shared_writes(rendered) if rendered
        result
      end

      # @api private
      def live_channel?
        !channel.nil?
      end

      # @api private
      # @return [Boolean] whether changes wait for a render to send them
      def render_pending?
        live_connection.changeset_for(self).any? || collection_streams_pending?
      end

      # @param channel [ActionCable::Channel::Base]
      def connect(channel)
        self.channel = channel
        run_callbacks(:connect) { self.subscribed = true }
        refuse! unless subscribed?
      ensure
        self.channel = nil unless subscribed?
      end

      def disconnect
        run_callbacks :disconnect do
          stop_stream

          @channel = nil
          @previous_render_context&.clear
          @previous_render_context = nil
        end
      ensure
        live_connection&.remove_component(self)
        @live_connection = nil
      end

      def destroy
        broadcast_destroy

        # Destroy children as well
        owned_children.each(&:destroy)
      end

      # Stop the component because the person may no longer use it, from an
      # action, a callback, a stream callback or a render over the socket.
      # The client keeps its markup, marks it refused and dispatches
      # live:refused with the reason.
      #
      # @param reason [String, Symbol, nil]
      # @raise [LiveCable::Refused] always
      # @return [void]
      def refuse!(reason = nil)
        raise LiveCable::Refused, reason
      end

      # Allow the component to access the identified_by methods from the connection
      def respond_to_missing?(method_name, _include_private = false)
        return false unless channel

        channel.connection.identifiers.include?(method_name)
      end

      def method_missing(method_name, *, &)
        if channel.nil?
          raise_missing_identifier(method_name) if ActionCable.server.connection_identifiers.include?(method_name)

          return super
        end
        return super if channel.connection.identifiers.exclude?(method_name)

        channel.connection.public_send(method_name, *, &)
      end

      private

      # @param name [Symbol] An identifier of the ActionCable connection
      # @raise [NameError] always
      # @return [void]
      def raise_missing_identifier(name)
        component = self.class.name
        message = "#{component}##{name} is an identifier of the ActionCable connection, and #{component} isn't " \
                  'subscribed: it is rendering for the page load, its parent is rendering it before it ' \
                  'subscribes, or it has disconnected. Read it in `after_connect`, or pass what it is needed for ' \
                  'as a default'
        raise NameError.new(message, name, receiver: self)
      end
    end
  end
end
