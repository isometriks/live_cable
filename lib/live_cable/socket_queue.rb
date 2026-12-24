# frozen_string_literal: true

module LiveCable
  # One socket's work, run in order by one worker job at a time. Each piece
  # runs in a job of its own, posted after the last, so a busy socket holds a
  # single thread of the pool and the others take their turn in between.
  #
  # @api private
  class SocketQueue
    # @yield posts a job that calls #run_next, or raises when it can't
    def initialize(&post)
      @post = post
      @lock = Mutex.new
      @waiting = []
      @running = false
    end

    # @yield the work
    # @return [void]
    def push(&work)
      lock.synchronize do
        waiting << work
        next if running

        post.call
        self.running = true
      end
    end

    # @yield [work] runs one piece of work; whatever it raises, the queue goes on
    # @yieldparam work [Proc]
    # @return [void]
    def run_next
      work = lock.synchronize { waiting.shift }
      yield work if work
    ensure
      hand_on
    end

    private

    # @return [Proc]
    attr_reader :post

    # @return [Mutex]
    attr_reader :lock

    # @return [Array<Proc>]
    attr_reader :waiting

    # @return [Boolean] whether a job is posted or running
    attr_accessor :running

    # @return [void]
    def hand_on
      lock.synchronize { waiting.empty? ? self.running = false : post.call }
    rescue Concurrent::RejectedExecutionError
      # The server is stopping, and drops the work it hasn't started
      nil
    end
  end
end
