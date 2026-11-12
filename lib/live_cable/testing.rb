# frozen_string_literal: true

module LiveCable
  # Test helpers for unit testing LiveCable components without a browser
  # or a real ActionCable connection.
  #
  # Include the module in your specs and use +live_mount+ to mount a
  # component. Actions and reactive updates are dispatched through the real
  # message pipeline, so action whitelisting, parameter parsing, writability
  # checks, change tracking, and re-rendering are all exercised exactly as
  # they are in production.
  #
  # @example RSpec
  #   RSpec.describe Live::Counter do
  #     include LiveCable::Testing
  #
  #     it 'increments by the step size' do
  #       counter = live_mount('counter', step: 2)
  #
  #       counter.perform(:increment)
  #
  #       expect(counter.count).to eq(2)
  #       expect(counter.rendered).to have_css('[data-testid="counter-value"]', text: '2')
  #     end
  #   end
  module Testing
    RENDER_STATES = ObjectSpace::WeakKeyMap.new
    private_constant :RENDER_STATES

    # @api private
    # @param connection [LiveCable::Connection]
    # @return [RenderStates] What the client would hold for each component
    #   on the connection
    def self.render_states(connection)
      RENDER_STATES[connection] ||= RenderStates.new
    end

    # Mount a component for testing.
    #
    # Mirrors what +LiveChannel#subscribed+ does in production: the component
    # is registered on a connection, defaults are applied, lifecycle connect
    # callbacks run, and the initial render is broadcast.
    #
    # @param component [String, Class, LiveCable::Component] Component name
    #   (e.g. 'counter' or 'chat/room'), component class, or instance
    # @param id [String] The component id (defaults to 'test')
    # @param connection [LiveCable::Connection, nil] Mount onto an existing
    #   test connection (from another mounted component) to share state
    #   between components
    # @param identifiers [Hash] ActionCable connection identifiers made
    #   available to the component (e.g. current_user: user)
    # @param at [String, nil] The path and query of the page the component
    #   is on, as the client sends it (e.g. '/products?page=2')
    # @param raise_errors [Boolean] Raise errors from mounting (connect
    #   callbacks and the first render), actions, rendering and stream
    #   callbacks instead of broadcasting an _error like production does
    #   (default true). A refuse! is never raised; see TestComponent#refused?
    # @param defaults [Hash] Default values for reactive variables
    # @return [LiveCable::Testing::TestComponent]
    def live_mount(component, id: 'test', connection: nil, identifiers: {}, at: nil, raise_errors: true, **defaults)
      connection ||= build_test_connection(raise_errors:)

      instance =
        case component
        when LiveCable::Component then component
        when Class then component.new(id)
        else LiveCable.instance_from_string(component.to_s, id)
        end

      state = Testing.render_states(connection).restart(instance.live_id)
      channel = TestChannel.new(identifiers, path: at, render_state: state)
      test_component = TestComponent.new(instance, connection, channel)

      connection.synchronize do
        connection.add_component(instance)
        instance.defaults = defaults
        instance.apply_defaults
        connection.subscribe_component(instance, test_component.channel, rendered: false)
      rescue StandardError, ScriptError => error
        connection.handle_error(instance, error, channel: test_component.channel)
      end

      test_component
    end

    private

    def build_test_connection(raise_errors:)
      require 'action_controller/test_case'

      request = ActionDispatch::TestRequest.create('rack.session' => ActionController::TestSession.new)
      connection = LiveCable::Connection.new(request)

      if raise_errors
        # @param component [LiveCable::Component, nil]
        # @param error [Exception]
        # @return [void]
        # @raise [Exception] the error, unless it is a refusal
        def connection.handle_error(component, error, **)
          return super if error.is_a?(LiveCable::Refused)

          raise error
        end
      end

      connection
    end
  end
end
