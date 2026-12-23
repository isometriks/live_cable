# frozen_string_literal: true

require 'rails_helper'

RSpec.describe LiveCable::ActionCableConnection do
  let(:connection) { ApplicationCable::Connection.new(ActionCable.server, Rack::MockRequest.env_for('/cable')) }

  it 'gives every socket a LiveCable::Connection without the application declaring one' do
    expect(connection.live_connection).to be_a(LiveCable::Connection)
    expect(connection.live_connection).to equal(connection.live_connection)
  end

  it 'builds a single LiveCable::Connection when two subscribes ask for it at once' do
    building = Queue.new
    allow(LiveCable::Connection).to receive(:new).and_wrap_original do |original, *args|
      building << true
      sleep 0.1
      original.call(*args)
    end

    first = Thread.new { connection.live_connection }
    building.pop
    second = Thread.new { connection.live_connection }

    expect(first.value).to equal(second.value)
  end

  describe 'commands from the client' do
    let(:jobs) { [] }
    let(:handled) { [] }

    let(:pool) { ActionCable::Server::Worker.new(max_size: 1) }
    let(:websocket) { instance_double(ActionCable::Connection::WebSocket, alive?: true) }

    after { pool.halt }

    before do
      allow(connection).to receive(:worker_pool).and_return(pool)
      allow(pool.executor).to receive(:post) { |&job| jobs << job }
      allow(connection).to receive(:websocket).and_return(websocket)
      allow(connection).to receive(:handle_channel_command) { |payload| handled << payload['data'] }
    end

    def frame(channel, data)
      { command: 'message', identifier: { channel: channel, id: 'x' }.to_json, data: data }.to_json
    end

    # Runs each job as the pool would, those posted meanwhile included
    def run_jobs
      jobs.shift.call while jobs.any?
    end

    it 'runs LiveChannel commands in the order they arrived, one job at a time' do
      %w[h he hel].each { |value| connection.receive(frame('LiveChannel', value)) }
      expect(jobs.size).to eq(1)

      run_jobs

      expect(handled).to eq(%w[h he hel])
    end

    it 'posts a job again for a command that arrives once the queue is empty' do
      connection.receive(frame('LiveChannel', 'first'))
      run_jobs
      connection.receive(frame('LiveChannel', 'second'))
      run_jobs

      expect(handled).to eq(%w[first second])
    end

    it 'goes on after a command that raises' do
      allow(connection).to receive(:handle_channel_command) do |payload|
        raise 'boom' if payload['data'] == 'bad'

        handled << payload['data']
      end
      %w[bad good].each { |value| connection.receive(frame('LiveChannel', value)) }

      run_jobs

      expect(handled).to eq(%w[good])
    end

    it "goes on after one of the worker's own callbacks raises" do
      attempts = 0
      allow(pool).to receive(:invoke).and_wrap_original do |original, *args, **options|
        raise 'executor hook' if (attempts += 1) == 1

        original.call(*args, **options)
      end
      %w[lost second third].each { |value| connection.receive(frame('LiveChannel', value)) }

      expect { run_jobs }.to raise_error('executor hook')
      run_jobs
      connection.receive(frame('LiveChannel', 'fourth'))
      run_jobs

      expect(handled).to eq(%w[second third fourth])
    end

    it 'posts again after a job that could not be posted' do
      allow(pool.executor).to receive(:post).and_raise(ThreadError)
      expect { connection.receive(frame('LiveChannel', 'first')) }.to raise_error(ThreadError)

      allow(pool.executor).to receive(:post) { |&job| jobs << job }
      connection.receive(frame('LiveChannel', 'second'))
      run_jobs

      expect(handled).to eq(%w[first second])
    end

    it 'keeps what a message holds out of the log when the socket closes first' do
      log = StringIO.new
      logger = ActionCable::Connection::TaggedLoggerProxy.new(ActiveSupport::TaggedLogging.new(Logger.new(log)),
        tags: [])
      allow(connection).to receive(:logger).and_return(logger)
      connection.receive(frame('LiveChannel', 'hunter2'))
      allow(websocket).to receive(:alive?).and_return(false)

      run_jobs

      expect(log.string).to include('after the WebSocket was closed')
      expect(log.string).not_to include('hunter2')
    end

    it 'drops what is waiting when the pool stops taking jobs, as ActionCable does' do
      %w[first second third].each { |value| connection.receive(frame('LiveChannel', value)) }
      allow(pool.executor).to receive(:post).and_raise(Concurrent::RejectedExecutionError)

      run_jobs

      expect(handled).to eq(%w[first])
    end

    it 'leaves other channels\' commands to ActionCable' do
      expect(connection).to receive(:send_async).with(:dispatch_websocket_message, frame('ChatChannel', 'LiveChannel'))

      connection.receive(frame('ChatChannel', 'LiveChannel'))
    end

    it 'leaves a frame it cannot read to ActionCable' do
      expect(connection).to receive(:send_async).with(:dispatch_websocket_message, 'LiveChannel?')

      connection.receive('LiveChannel?')
    end
  end

  describe 'on the worker pool' do
    let(:pool) { ActionCable::Server::Worker.new(max_size: 2) }

    after { pool.halt }

    # @return [ApplicationCable::Connection]
    def socket
      ApplicationCable::Connection.new(ActionCable.server, Rack::MockRequest.env_for('/cable')).tap do |connection|
        allow(connection).to receive(:worker_pool).and_return(pool)
      end
    end

    it "lets another socket's work in while one has a backlog" do
      done = Queue.new
      busy = socket
      other = socket

      4.times { |n| busy.enqueue_live_work { sleep(0.05) && (done << "busy #{n}") } }
      other.enqueue_live_work { done << 'other' }

      expect(Array.new(5) { done.pop(timeout: 5) }).to eq(['other', 'busy 0', 'busy 1', 'busy 2', 'busy 3'])
    end
  end

  it 'queues a broadcast behind the commands already waiting' do
    jobs = []
    pool = instance_double(ActionCable::Server::Worker, executor: Concurrent::ImmediateExecutor.new)
    allow(pool).to receive(:invoke) { |receiver, method, work, **| receiver.send(method, work) }
    allow(pool.executor).to receive(:post) { |&job| jobs << job }
    allow(connection).to receive(:worker_pool).and_return(pool)
    handled = []
    channel = LiveChannel.new(connection, 'live')
    receive_broadcast = channel.send(:worker_pool_stream_handler, 'chat', ->(message) { handled << message })

    connection.enqueue_live_work { handled << 'command' }
    receive_broadcast.call('broadcast')
    jobs.shift.call while jobs.any?

    expect(handled).to eq(%w[command broadcast])
  end

  it 'declares no identifier of its own' do
    expect(ApplicationCable::Connection.identifiers).not_to include(:live_connection)
  end

  it 'leaves remote disconnection by the application\'s own identifiers possible' do
    # Every declared identifier has to be supplied to address a remote
    # connection, and a per-socket object could never be. The dummy app
    # happens to identify by current_user; any identifier, or none, would do.
    expect { ActionCable.server.remote_connections.where(current_user: 'guest') }.not_to raise_error
  end
end
