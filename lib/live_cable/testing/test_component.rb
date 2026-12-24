# frozen_string_literal: true

require 'delegate'

module LiveCable
  module Testing
    # Wraps a mounted component for testing. Delegates unknown methods to
    # the component itself, so reactive variables and component methods can
    # be read directly (e.g. +counter.count+).
    class TestComponent < SimpleDelegator
      # @return [LiveCable::Connection]
      attr_reader :connection

      # @return [LiveCable::Testing::TestChannel]
      attr_reader :channel

      def initialize(component, connection, channel)
        super(component)
        @connection = connection
        @channel = channel
      end

      # @return [LiveCable::Component] The underlying component instance
      def component
        __getobj__
      end

      # Dispatch an action through the real message pipeline, as if it was
      # triggered by live-action or live-form in the browser.
      #
      # Params go through a query-string round trip, so values arrive as
      # ActionController::Parameters with string values - exactly like
      # production.
      #
      # @param action [Symbol, String] The action name
      # @param params [Hash] Parameters for the action
      def perform(action, params = {})
        receive_message(
          '_action' => action.to_s,
          'params' => ::Rack::Utils.build_nested_query(params)
        )
      end

      # Submit the form the component rendered for an action, with the fields
      # it holds and those given, as the browser would. Raises for a field,
      # option or button the form doesn't have.
      #
      # @param action [Symbol, String] The action in the form's live-form
      # @param fields [Hash] What the user fills in, by field name, nested as
      #   the action's params are
      # @param button [String, nil] The submit button pressed, by its label or name
      # @param named [Hash] The same as fields, without braces; a field named
      #   button needs them
      # @return [void]
      def submit_form(action, fields = {}, button: nil, **named)
        form = Form.find(rendered_html, live_id, action.to_s)
        form.fill(fields.merge(named))

        receive_message('_action' => action.to_s, 'params' => form.submit(button:))
      end

      # Update a writable reactive variable, as if the client sent a
      # live-reactive input update. Raises (or broadcasts an _error when
      # mounted with raise_errors: false) for non-writable variables.
      #
      # @param name [Symbol, String] The reactive variable name
      # @param value [Object] The new value
      def set_reactive(name, value)
        receive_message(
          '_action' => '_reactive',
          'name' => name.to_s,
          'value' => value
        )
      end

      # Simulate an external ActionCable broadcast arriving on a stream the
      # component subscribed to via stream_from.
      #
      # @param stream_name [String] The stream name
      # @param payload [Object] The broadcast payload
      def receive_stream(stream_name, payload)
        channel.broadcast_to(stream_name, payload)
      end

      # Everything the component has broadcast since mounting (renders,
      # acks, status updates, errors), oldest first.
      #
      # @param key [Symbol, nil] Filter to broadcasts containing this key
      #   (e.g. :_refresh, :_ack, :_error, :_status)
      # @return [Array<Hash>]
      def broadcasts(key = nil)
        return channel.transmissions.dup unless key

        channel.transmissions.select { |broadcast| broadcast.key?(key) }
      end

      # Forget previously captured broadcasts. Useful after mounting, to
      # assert on the effects of a single action. Doesn't affect rendered.
      def clear_broadcasts
        channel.transmissions.clear
      end

      # Whether the component called refuse!, which stops it on the client.
      # The reason is in broadcasts(:_refused).last[:_reason].
      #
      # @return [Boolean]
      def refused?
        channel.transmissions.any? { |broadcast| broadcast[:_refused] }
      end

      # All events the component has dispatched via dispatch_event, in
      # order, whether they rode along with a render or an _ack, or were
      # broadcast on their own.
      #
      # @return [Array<Hash>] Event hashes ({ name:, detail:, window: })
      def dispatched_events
        broadcasts(:_events).flat_map { |broadcast| broadcast[:_events] }
      end

      # The component's current HTML, reconstructed from the _refresh
      # broadcasts sent on its connection the same way the JavaScript client
      # builds the DOM, including what its subscribed children sent on their
      # own channels.
      #
      # @return [String]
      def rendered_html
        Testing.render_states(connection).html(live_id)
      end

      # The rendered HTML wrapped in a Capybara node, for use with matchers
      # like have_css / have_content. Requires the capybara gem.
      #
      # @return [Capybara::Node::Simple]
      def rendered
        # ::-prefixed because Delegator subclasses can't resolve top-level
        # constants through their BasicObject ancestry
        unless defined?(::Capybara)
          raise ::LiveCable::Error,
            'Capybara is required for rendered - add it to your Gemfile or use rendered_html'
        end

        ::Capybara.string(rendered_html)
      end

      # The keys of a collection stream's rows as the client holds them, in
      # order, including what the component sent on its own channel and
      # inside a parent's renders. Empty while the stream isn't shown.
      #
      # @param name [Symbol] The stream's name
      # @return [Array<String>]
      def stream_ids(name)
        template, stream = stream_location(name)
        return [] unless stream

        Testing.render_states(connection).stream_keys(live_id, Rendering::RenderResult.template_hash(template), stream)
      end

      # The row ops the component's own renders sent for a collection stream
      # since the last clear_broadcasts, oldest first, as
      # ["a", key, values] and the like. A render that sent the stream whole
      # appears as ["reset", keys].
      #
      # @param name [Symbol] The stream's name
      # @return [Array<Array>]
      def stream_ops(name)
        template, stream = stream_location(name)
        return [] unless stream

        template_hash = Rendering::RenderResult.template_hash(template)

        broadcasts(:_refresh).flat_map do |broadcast|
          refresh = broadcast[:_refresh].as_json
          next [] unless refresh[Rendering::RenderResult::TEMPLATE.name] == template_hash

          update = update_at(refresh[Rendering::RenderResult::PARTS.name]&.[](stream.part), stream.path)
          next [] unless update.is_a?(Hash)

          if update.key?(Rendering::Tree::SCOPE)
            [['reset', update[Rendering::Tree::KEYS]]]
          else
            update.fetch(Rendering::Tree::OPS, [])
          end
        end
      end

      # Subscribe a child this component rendered inline, as the child's own
      # controller does once the render reaches the page. The child sends its
      # render if anything changed for it since, or only its status.
      #
      # @param live_id [String] The child's live id (e.g. 'todo/write')
      # @return [LiveCable::Testing::TestComponent]
      def subscribe_child(live_id)
        child = connection.get_component(live_id)
        raise ::LiveCable::Error, "No component #{live_id.inspect} has been rendered on this connection" unless child

        child_channel = TestChannel.new(
          path: channel.params[:path],
          connection: channel.connection,
          render_state: Testing.render_states(connection).state(live_id)
        )
        test_child = TestComponent.new(child, connection, child_channel)

        begin
          connection.subscribe_component(child, test_child.channel, rendered: true)
        rescue StandardError, ScriptError => error
          connection.handle_error(child, error, channel: test_child.channel)
        end

        test_child
      end

      # Disconnect the component and the children it renders, running
      # disconnect lifecycle callbacks and cleaning up their state - like a
      # client unsubscribing.
      def unmount
        connection.synchronize { connection.disconnect_component(component) }
      end

      private

      # @param name [Symbol]
      # @return [Array(String, LiveCable::Rendering::Streams::Stream), nil]
      def stream_location(name)
        component.collection_stream_named(name)
        component.rendered_collection_stream(name)
      end

      # What a part's update puts at a stream's path: a node sent whole, or
      # a diff of the one held
      #
      # @param update [Hash, String, nil] A part's update
      # @param path [Array<Array(Integer, Integer)>] The stream's path
      # @return [Hash, String, nil]
      def update_at(update, path)
        path.reduce(update) do |value, (scope, index)|
          break unless value.is_a?(Hash)

          if value.key?(Rendering::Tree::SCOPE)
            Rendering::Tree.node_at(value, [[scope, index]])
          else
            value.dig(Rendering::Tree::VALUES, index.to_s)
          end
        end
      end

      def receive_message(message)
        if component.live_connection.equal?(connection) && !component.subscribed?
          error = ::LiveCable::Error.new("#{component.class.name} didn't connect, so it cannot receive messages")
          return connection.handle_error(component, error, channel:)
        end

        connection.receive(component, { 'messages' => [message] })
      rescue StandardError, ScriptError => error
        connection.handle_error(component, error, channel:)
      end
    end
  end
end
