# frozen_string_literal: true

module LiveCable
  # Prepended to ActionCable::Connection::Base by the engine, so every socket
  # carries its LiveCable::Connection without the application declaring
  # anything.
  #
  # Deliberately not an identifier. The identified_by values make up a
  # connection's identity, which remote_connections.where(...) has to match in
  # full to disconnect a socket, and a per-socket object can never be named
  # there. Keeping LiveCable off the identifiers leaves that mechanism working
  # for the application's own, such as current_user.
  module ActionCableConnection
    LOCK = Mutex.new

    def initialize(...)
      super
      @live_work = SocketQueue.new { post_live_work }
    end

    # @return [LiveCable::Connection]
    def live_connection
      # A socket's subscribes run as concurrent jobs on ActionCable's worker pool
      @live_connection || LOCK.synchronize { @live_connection ||= LiveCable::Connection.new(request) }
    end

    # Runs work for the socket's components after what is already waiting
    #
    # @api private
    # @yield the work
    # @return [void]
    def enqueue_live_work(&)
      live_work.push(&)
    end

    # Called in the order the client sent, on the thread reading the socket
    #
    # @param websocket_message [String]
    # @return [void]
    def receive(websocket_message)
      return super unless live_channel_command?(websocket_message)

      enqueue_live_work do
        # ActionCable would log the whole message, form fields included
        next logger.error('Ignoring message processed after the WebSocket was closed') unless websocket.alive?

        dispatch_websocket_message(websocket_message)
      end
    end

    private

    # @return [LiveCable::SocketQueue]
    attr_reader :live_work

    # The queue goes on outside the worker's callbacks, which can raise before
    # they reach the work
    #
    # @return [void]
    def post_live_work
      worker_pool.executor.post do
        live_work.run_next { |work| worker_pool.invoke(self, :run_live_work, work, connection: self) }
      end
    end

    # @param work [Proc]
    # @return [void]
    def run_live_work(work)
      work.call
    end

    # @param websocket_message [String]
    # @return [Boolean]
    def live_channel_command?(websocket_message)
      return false unless websocket_message.include?('LiveChannel')

      ActiveSupport::JSON.decode(decode(websocket_message)['identifier'])['channel'] == 'LiveChannel'
    rescue StandardError
      false
    end
  end
end
