# frozen_string_literal: true

module LiveCable
  module Testing
    # Stand-in for an ActionCable channel. Records streams started via
    # stream_from so tests can trigger their callbacks with receive_stream,
    # and payloads sent by components.
    class TestChannel
      # @return [Hash<String, Hash>] Stream name => { coder:, callback: }
      attr_reader :streams

      # @return [Array<Hash>] Payloads sent by components through this channel
      attr_reader :transmissions

      # @return [Array<Hash>] Every _refresh payload sent, including any
      #   since cleared from transmissions
      attr_reader :refreshes

      # @return [LiveCable::Testing::TestCableConnection]
      attr_reader :connection

      # @return [ActiveSupport::HashWithIndifferentAccess] The subscribe params
      attr_reader :params

      # @param identifiers [Hash] ActionCable connection identifiers, for a new TestCableConnection
      # @param path [String, nil] The path and query of the page the component is on
      # @param connection [LiveCable::Testing::TestCableConnection, nil] One to
      #   share with another channel instead
      # @param render_state [LiveCable::Testing::RenderState, nil] applies each
      #   _refresh sent, as the client does
      def initialize(identifiers = {}, path: nil, connection: nil, render_state: nil)
        @params = ActiveSupport::HashWithIndifferentAccess.new(path:)
        @streams = {}
        @transmissions = []
        @refreshes = []
        @connection = connection || TestCableConnection.new(identifiers)
        @render_state = render_state
      end

      # Records a copy, as the wire would, so a value changed in place after
      # it was sent doesn't show in what the test reads back
      #
      # @param data [Hash] The payload
      # @return [void]
      def broadcast(data)
        data = data.deep_dup
        transmissions << data
        return unless data.key?(:_refresh)

        refreshes << data[:_refresh]
        render_state&.queue(data[:_refresh])
      end

      def stream_from(name, coder: nil, &block)
        @streams[name] = { coder:, callback: block }
      end

      def stop_stream_from(name)
        @streams.delete(name)
      end

      # Simulate an external broadcast arriving on a stream.
      # The payload goes through the stream's coder round trip, so a Hash
      # payload arrives with string keys just like a production broadcast.
      #
      # @param name [String] The stream name passed to stream_from
      # @param payload [Object] The broadcast payload
      def broadcast_to(name, payload)
        stream = @streams.fetch(name) do
          raise LiveCable::Error, "Component is not streaming from #{name.inspect} " \
                                  "(active streams: #{@streams.keys.inspect})"
        end

        callback = stream[:callback]
        raise LiveCable::Error, "Stream #{name.inspect} has no callback" unless callback

        coder = stream[:coder]
        payload = coder.decode(coder.encode(payload)) if coder

        callback.call(payload)
      end

      private

      # @return [LiveCable::Testing::RenderState, nil] What the client holds
      #   for the component, which each _refresh sent updates
      attr_reader :render_state
    end
  end
end
