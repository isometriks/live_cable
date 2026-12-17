# frozen_string_literal: true

require 'monitor'

module LiveCable
  class Connection
    include ComponentManagement
    include StateManagement
    include Messaging
    include Broadcasting
    include ErrorHandling

    SHARED_CONTAINER = '_shared'

    def initialize(request)
      @request = request
      @containers = Hash.new { |hash, key| hash[key] = Container.new }
      @components = {}
      @monitor = Monitor.new
      @render_depth = 0
    end

    # Run a block holding this connection's lock.
    #
    # One Connection is shared by every component on a socket, but ActionCable
    # runs a socket's work - each incoming message, each subscribe and
    # unsubscribe, each stream_from callback - as separate jobs on a worker
    # pool shared by the whole server, with nothing keeping two jobs for the
    # same socket apart. Every such entry point holds this lock for its whole
    # duration, action and render included, so a stream callback can't land
    # between an action's write and the push that follows it.
    #
    # A Monitor rather than a Mutex because the calls nest: receive ->
    # broadcast_changeset -> add_component all take it again on one thread.
    # Only ever one connection's lock per job - never take another
    # connection's while holding this one.
    def synchronize(&)
      monitor.synchronize(&)
    end

    # @return [Boolean] whether the current thread holds this connection's lock
    def synchronized?
      monitor.mon_owned?
    end

    # @api private
    # Marks a component render, callbacks included, for the guards that
    # stream changes can't run inside one
    #
    # @yield The render
    # @return [Object] What the block returns
    def rendering
      self.render_depth += 1
      yield
    ensure
      self.render_depth -= 1
    end

    # @return [Boolean] whether a component on this connection is rendering
    def rendering?
      render_depth.positive?
    end

    # A fresh controller, view, request and response per socket render, on an
    # env made from the socket's request and kept until a code reload
    # replaces ApplicationController.
    #
    # @param path [String, nil] the path and query of the page the component
    #   is on, as the client sent it
    # @return [ActionView::Base]
    def view_context(path = nil)
      # Its own memoizer, rebuilt when a code reload replaces ApplicationController
      unless ApplicationController.equal?(@renderer&.controller)
        @renderer = Rendering::ControllerRenderer.new(ApplicationController, request)
      end

      @renderer.build_controller(path).view_context
    end

    private

    # @return [ActionDispatch::Request]
    attr_reader :request

    # @return [Hash<String, Container>]
    attr_reader :containers

    # @return [Hash<String, Component>]
    attr_reader :components

    # @return [Monitor]
    attr_reader :monitor

    # @return [Integer] How many component renders are running, nested
    attr_accessor :render_depth
  end
end
