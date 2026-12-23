# frozen_string_literal: true

require 'rails_helper'

RSpec.describe LiveChannel, type: :channel do
  let(:live_connection) { LiveCable::Connection.new(ActionDispatch::TestRequest.create) }

  before do
    stub_connection(live_connection:)
  end

  # Build the component as normal, then make one of its methods raise
  def build_component_that_fails(method, message)
    allow(LiveCable).to receive(:instance_from_string).and_wrap_original do |original, *args|
      original.call(*args).tap do |component|
        allow(component).to receive(method).and_raise(RuntimeError, message)
      end
    end
  end

  describe '#subscribed' do
    it 'renders the component' do
      subscribe(component: 'counter', id: 'c1')

      expect(subscription).to be_confirmed
      expect(transmissions.last).to have_key('_refresh')
    end

    it 'renders the component for the path the client subscribes from' do
      subscribe(component: 'page_context', id: 'p1', path: '/page_context?q=shoes')

      html = transmissions.last['_refresh']['p'].join
      expect(html).to include('href="/page_context?page=2"', '<span data-testid="query">shoes</span>')
    end

    it 'marks the frame it sends as the subscribe' do
      subscribe(component: 'counter', id: 'c1')

      expect(transmissions.last).to include('_subscribed' => true, '_reply' => false)
    end

    it 'marks the status it sends for a component its parent already rendered' do
      subscribe(component: 'todo_list', id: 'list')
      subscribe(component: 'todo', id: 'write')

      expect(transmissions.last).to include('_status' => 'subscribed', '_subscribed' => true)
    end

    it 'renders what changed for a component its parent rendered before it subscribed' do
      subscribe(component: 'counter_host', id: 'host')
      child = live_connection.get_component('shared_counter/inline')
      live_connection.synchronize do
        child.bump
        live_connection.broadcast_changeset
      end

      subscribe(component: 'shared_counter', id: 'inline')

      expect(transmissions.last).to include('_subscribed' => true, '_reply' => false)
      expect(transmissions.last['_refresh']['p'].compact).to eq(['1'])
    end

    it 'shows a reload box, unreported, to a page too old for a component that declares streams' do
      allow(Rails.error).to receive(:report)
      LiveCable.configuration.verbose_errors = false

      subscribe(component: 'stream_feed', id: 'old')

      expect(transmissions.last['_error']).to include('This page is out of date. Reload to continue.')
      expect(transmissions.last).not_to have_key('_refresh')
      expect(Rails.error).not_to have_received(:report)
    ensure
      LiveCable.configuration.verbose_errors = true
    end

    it 'subscribes a component that declares streams from a page that speaks the protocol' do
      subscribe(component: 'stream_feed', id: 'new', protocol: LiveChannel::STREAM_OPS)

      expect(transmissions.last).to have_key('_refresh')
    end

    it 'subscribes a component without streams from an older page' do
      subscribe(component: 'counter', id: 'old')

      expect(transmissions.last).to have_key('_refresh')
    end

    describe 'the parts a render left unchanged' do
      def refresh_after(component, id, protocol, &change)
        subscribe(component:, id:, protocol:)
        live_connection.synchronize do
          change.call(live_connection.get_component("#{component}/#{id}"))
          live_connection.broadcast_changeset
        end
        transmissions.last['_refresh']
      end

      it 'are left out for a page that can place the rest by index' do
        parts = refresh_after('shared_counter', 'sparse', LiveChannel::SPARSE_PARTS, &:bump)['p']

        expect(parts).to be_a(Hash)
        expect(parts.values).to eq(['1'])
      end

      it 'are null for an older page, whose changed part sits at the same index' do
        sparse = refresh_after('shared_counter', 'sparse', LiveChannel::SPARSE_PARTS, &:bump)['p']
        padded = refresh_after('shared_counter', 'padded', LiveChannel::STREAM_OPS, &:bump)['p']

        expect(padded).to include(nil)
        expect(padded.index(padded.compact.first).to_s).to eq(sparse.keys.first)
      end

      it 'leave a first render the whole list' do
        subscribe(component: 'shared_counter', id: 'first', protocol: LiveChannel::SPARSE_PARTS)

        expect(transmissions.last['_refresh']['p']).to be_an(Array)
      end
    end

    it 'transmits an _error when no component could be built' do
      allow(Rails.error).to receive(:report)

      subscribe(component: 'no_such_component', id: 'c1')

      expect(Rails.error).to have_received(:report).with(an_instance_of(LiveCable::Error), context: a_kind_of(Hash))
      expect(transmissions.last['_error']).to include('LiveCable::Error')
    end

    it 'transmits an _error when the component fails before it has a channel' do
      allow(Rails.error).to receive(:report)
      build_component_that_fails(:apply_defaults, 'bad default')

      subscribe(component: 'counter', id: 'c1')

      expect(transmissions.last['_error']).to include('bad default')
    end

    it 'transmits an _error when the component fails to load with a SyntaxError' do
      allow(Rails.error).to receive(:report)
      allow(LiveCable).to receive(:instance_from_string).and_raise(SyntaxError, 'unexpected end-of-input')

      expect { subscribe(component: 'counter', id: 'c1') }.not_to raise_error

      expect(transmissions.last['_error']).to include('unexpected end-of-input')
    end

    it 'transmits only an _error when an initial value fails' do
      allow(Rails.error).to receive(:report)

      subscribe(component: 'failing_initial', id: 'f1')

      expect(transmissions.map(&:keys)).to eq([['_error']])
    end

    it 'transmits the refusal when the component refuses on subscribe' do
      allow(LiveCable).to receive(:instance_from_string).and_wrap_original do |original, *args|
        original.call(*args).tap do |component|
          allow(component).to receive(:check_on_connect) { component.refuse!('no_access') }
        end
      end

      subscribe(component: 'revocable', id: 'r1')

      expect(subscription).to be_confirmed
      expect(transmissions.map(&:keys)).to eq([%w[_error _refused _reason]])
      expect(transmissions.last['_reason']).to eq('no_access')
    end

    it 'lets the client unsubscribe clean up a component whose subscribe failed' do
      allow(Rails.error).to receive(:report)
      build_component_that_fails(:broadcast_render, 'bad template')

      subscribe(component: 'counter', id: 'c1')
      expect(live_connection.get_component('counter/c1')).to be_present

      unsubscribe

      expect(live_connection.get_component('counter/c1')).to be_nil
    end

    it 'lets before_connect read connection identifiers' do
      stub_connection(live_connection:, current_user: 'ann')

      subscribe(component: 'connect_gate', id: 'g1')

      expect(live_connection.get_component('connect_gate/g1').user).to eq('ann')
    end

    it 'refuses the component and drops it when a connect callback halts' do
      allow(Rails.error).to receive(:report)
      stub_connection(live_connection:, current_user: 'intruder')

      subscribe(component: 'connect_gate', id: 'g1')

      expect(transmissions.map(&:keys)).to eq([%w[_error _refused _reason]])
      expect(transmissions.last['_reason']).to be_nil
      expect(live_connection.get_component('connect_gate/g1')).to be_nil
      expect(Rails.error).not_to have_received(:report)
    end

    %w[intruder broken].each do |user|
      it "runs no disconnect callbacks for a component that didn't connect, as #{user}" do
        allow(Rails.error).to receive(:report)
        stub_connection(live_connection:, current_user: user)
        built = []
        allow(LiveCable).to receive(:instance_from_string).and_wrap_original do |original, *args|
          original.call(*args).tap do |component|
            allow(component).to receive(:disconnect)
            built << component
          end
        end

        subscribe(component: 'connect_gate', id: 'g1')
        unsubscribe

        expect(built.first).not_to have_received(:disconnect)
        expect(live_connection.get_component('connect_gate/g1')).to be_nil
      end
    end

    it 'refuses a connection whose live_connection is shadowed by a leftover identified_by' do
      stub_connection(live_connection: nil)

      expect do
        subscribe(component: 'counter', id: 'c1')
      end.to raise_error(LiveCable::Error, /identified_by :live_connection/)
    end

    # Live::Counter marks only :step writable; :count is server-only
    it 'applies defaults the server signed for this component' do
      subscribe(component: 'counter', id: 'c1',
        defaults: LiveCable::DefaultsSigner.sign({ count: 7 }, 'counter', 'c1'))

      expect(live_connection.get_component('counter/c1').count).to eq(7)
    end

    it 'lets an initial lambda read the signed defaults' do
      subscribe(component: 'default_reader', id: 'r1',
        defaults: LiveCable::DefaultsSigner.sign({ owner_id: 7 }, 'default_reader', 'r1'))

      expect(live_connection.get_component('default_reader/r1').user_id).to eq(7)
    end

    it 'ignores defaults the client sent unsigned, so a non-writable variable stays put' do
      subscribe(component: 'counter', id: 'c1', defaults: { count: 999 })

      expect(live_connection.get_component('counter/c1').count).to eq(0)
    end

    it "ignores another component's signed defaults replayed onto this one" do
      subscribe(component: 'counter', id: 'c1',
        defaults: LiveCable::DefaultsSigner.sign({ count: 999 }, 'counter', 'c2'))

      expect(live_connection.get_component('counter/c1').count).to eq(0)
    end

    it 'subscribes with the defaults the prerender used' do
      html = ApplicationController.render(inline: "<%= live('default_kind', id: 'k1', kind: :open) %>")
      span = Capybara.string(html).find('[data-testid="kind"]')

      subscribe(component: 'default_kind', id: 'k1', defaults: span['live-defaults'])

      expect(span.text).to eq('"open"')
      expect(live_connection.get_component('default_kind/k1').kind).to eq('open')
    end

    it 'prerenders children with the values their parent passed' do
      html = ApplicationController.render(inline: "<%= live('sharing_parent', id: 'p') %>")

      expect(Capybara.string(html)).to have_css('[data-testid="row-done"]', exact_text: 'false', count: 2)
    end
  end

  describe '#unsubscribed' do
    def identifier(component, id) = { channel: 'LiveChannel', component:, id: }.to_json

    it "unsubscribes the socket's other components when one component's disconnect callback raises" do
      allow(Rails.error).to receive(:report)
      subscriptions = ActionCable::Connection::Subscriptions.new(connection)
      subscriptions.add('identifier' => identifier('failing_disconnect', 'a'))
      subscriptions.add('identifier' => identifier('stream_test', 'b'))
      stream = live_connection.get_component('stream_test/b')

      subscriptions.unsubscribe_from_all

      expect(live_connection.get_component('failing_disconnect/a')).to be_nil
      expect(live_connection.get_component('stream_test/b')).to be_nil
      expect(stream.live_connection).to be_nil
      expect(Rails.error).to have_received(:report).with(an_object_having_attributes(message: 'save_last_seen failed'),
        context: a_kind_of(Hash))
    end
  end

  describe 'a child its parent showed and hid before the child subscribed' do
    def identifier(component, id) = { channel: 'LiveChannel', component:, id: }.to_json

    def flip(subscriptions)
      subscriptions.execute_command(
        'command' => 'message', 'identifier' => identifier('toggle_props_host', 'host'),
        'data' => { action: 'receive', messages: [{ _action: 'flip' }] }.to_json
      )
    end

    let(:subscriptions) { ActionCable::Connection::Subscriptions.new(connection) }

    before do
      subscriptions.add('identifier' => identifier('toggle_props_host', 'host'))
      2.times { flip(subscriptions) }
    end

    it "answers the child's late subscribe with a destroy instead of building it bare" do
      subscriptions.add('identifier' => identifier('counter', 'shown'))

      expect(live_connection.get_component('counter/shown')).to be_nil
      expect(transmissions.last).to include('_status' => 'destroy')
    end

    it 'forgets the child once its late subscribe is answered' do
      subscriptions.add('identifier' => identifier('counter', 'shown'))

      expect(live_connection.send(:abandoned)).to be_empty
    end

    it "builds it from its parent's defaults when the parent shows it again" do
      subscriptions.add('identifier' => identifier('counter', 'shown'))

      flip(subscriptions)

      expect(live_connection.get_component('counter/shown').count).to eq(7)
    end

    it 'still builds a root with that id from the defaults its page signed' do
      defaults = LiveCable::DefaultsSigner.sign({ count: 3 }, 'counter', 'shown')

      root = { channel: 'LiveChannel', component: 'counter', id: 'shown', defaults: }
      subscriptions.add('identifier' => root.to_json)

      expect(live_connection.get_component('counter/shown').count).to eq(3)
    end
  end

  describe 'a component that changed before it subscribed' do
    def identifier(component, id) = { channel: 'LiveChannel', component:, id: }.to_json

    def perform(subscriptions, action)
      subscriptions.execute_command(
        'command' => 'message', 'identifier' => identifier('lost_frame_host', 'host'),
        'data' => { action: 'receive', messages: [{ _action: action }] }.to_json
      )
    end

    let(:subscriptions) { ActionCable::Connection::Subscriptions.new(connection) }

    it 'is answered on subscribe with what changed meanwhile, so the page loses the child it dropped' do
      subscriptions.add('identifier' => identifier('lost_frame_host', 'host'))
      perform(subscriptions, 'show_panel')
      perform(subscriptions, 'collapse')
      sent = transmissions.size

      subscriptions.add('identifier' => identifier('lost_frame_panel', 'panel'))

      frame = transmissions.drop(sent).find { it.key?('_refresh') }
      expect(frame).to include('_subscribed' => true)
      expect(frame['_refresh']['p']).to include('false')
      expect(frame['_refresh'].to_s).not_to include('counter/leaf')
    end
  end

  describe 'a child whose own render had no channel, and is halted when it subscribes' do
    def identifier(component, id) = { channel: 'LiveChannel', component:, id: }.to_json

    def perform(subscriptions, action)
      subscriptions.execute_command(
        'command' => 'message', 'identifier' => identifier('gated_parent', 'host'),
        'data' => { action: 'receive', messages: [{ _action: action }] }.to_json
      )
    end

    let(:subscriptions) { ActionCable::Connection::Subscriptions.new(connection) }

    it 'is still told it is subscribed' do
      subscriptions.add('identifier' => identifier('gated_parent', 'host'))
      perform(subscriptions, 'unlock')
      perform(subscriptions, 'lock')
      sent = transmissions.size

      subscriptions.add('identifier' => identifier('gated_child', 'child'))

      expect(transmissions.drop(sent)).to include(a_hash_including('_status' => 'subscribed', '_subscribed' => true))
    end
  end

  describe 'defaults signed for one component' do
    it "aren't applied to another whose name and id join to the same live id" do
      html = ApplicationController.render(inline: "<%= live('counter', id: 'deep/1', count: 999) %>")
      blob = Capybara.string(html).find('[live-id]')['live-defaults']

      subscribe(component: 'counter/deep', id: '1', defaults: blob)

      expect(live_connection.get_component('counter/deep/1').count).to eq(0)
    end
  end

  describe 'replacing a subscription' do
    # A client re-subscribes a component whose defaults changed by
    # unsubscribing the old subscription and creating a new one
    def subscribe_with_count(count)
      subscribe(component: 'counter', id: 'c1',
        defaults: LiveCable::DefaultsSigner.sign({ count: }, 'counter', 'c1'))
      subscription
    end

    it 'builds a fresh component when the old subscription is gone first' do
      subscribe_with_count(1).unsubscribe_from_channel

      subscribe_with_count(2)

      expect(live_connection.get_component('counter/c1').count).to eq(2)
    end

    it 'replaces the component when the new subscribe is processed before the old unsubscribe' do
      old = subscribe_with_count(1)
      old_component = live_connection.get_component('counter/c1')
      allow(old_component).to receive(:disconnect).and_call_original

      subscribe_with_count(2)
      old.unsubscribe_from_channel

      expect(live_connection.get_component('counter/c1')).not_to equal(old_component)
      expect(live_connection.get_component('counter/c1').count).to eq(2)
      expect(old_component).to have_received(:disconnect).once
    end

    it "builds the new component though the old one's disconnect callback raises" do
      allow(Rails.error).to receive(:report)
      signed = ->(count) { LiveCable::DefaultsSigner.sign({ count: }, 'failing_disconnect', 'f1') }
      subscribe(component: 'failing_disconnect', id: 'f1', defaults: signed.call(1))
      old = subscription

      subscribe(component: 'failing_disconnect', id: 'f1', defaults: signed.call(2))
      replies = transmissions.dup
      old.unsubscribe_from_channel

      expect(replies.last).not_to have_key('_error')
      expect(live_connection.get_component('failing_disconnect/f1').count).to eq(2)
      expect(Rails.error).to have_received(:report).with(an_object_having_attributes(message: 'save_last_seen failed'),
        context: a_kind_of(Hash))
    end
  end

  describe 'rebuilding a parent from new defaults' do
    def subscribe_shell(account)
      subscribe(component: 'shell', id: 'shell',
        defaults: LiveCable::DefaultsSigner.sign({ account: }, 'shell', 'shell'))
      subscription
    end

    def child_render
      transmissions.reverse.find { |frame| frame['_subscribed'] }.dig('_refresh', 'c', 'counter/shell-child', 'p')
    end

    let!(:old_shell) { subscribe_shell(1) }
    let!(:old_child) do
      subscribe(component: 'counter', id: 'shell-child')
      subscription.perform_action('action' => 'receive', 'messages' => [{ '_action' => 'increment' }])
      subscription
    end

    it 'builds its children again when their unsubscribes arrive after its new subscribe' do
      old_shell.unsubscribe_from_channel
      subscribe_shell(5)
      old_child.unsubscribe_from_channel

      expect(child_render).to all(be_a(String))
      expect(live_connection.get_component('counter/shell-child').count).to eq(5)
    end

    it 'builds its children again though its disconnect callback raises' do
      allow(Rails.error).to receive(:report)
      shell = live_connection.get_component('shell/shell')
      allow(shell).to receive(:run_callbacks).and_wrap_original do |original, kind, *args, &block|
        raise 'save_last_seen failed' if kind == :disconnect

        original.call(kind, *args, &block)
      end

      old_shell.unsubscribe_from_channel
      subscribe_shell(5)
      old_child.unsubscribe_from_channel

      expect(live_connection.get_component('counter/shell-child').count).to eq(5)
    end

    it 'builds its children again when its new subscribe arrives before every unsubscribe' do
      subscribe_shell(5)
      old_shell.unsubscribe_from_channel
      old_child.unsubscribe_from_channel

      expect(child_render).to all(be_a(String))
      expect(live_connection.get_component('counter/shell-child').count).to eq(5)
    end
  end

  describe 'the children of a parent that disconnects' do
    it 'are disconnected when a failed render of the parent destroyed them' do
      host = subscribe(component: 'toggle_host', id: 'toggle') && subscription
      child = subscribe(component: 'counter', id: 'toggled') && subscription
      destroyed = live_connection.get_component('counter/toggled')
      allow(destroyed).to receive(:disconnect).and_call_original

      live_connection.handle_error(live_connection.get_component('toggle_host/toggle'), RuntimeError.new('boom'))
      host.unsubscribe_from_channel
      child.unsubscribe_from_channel

      expect(destroyed).to have_received(:disconnect).once
    end
  end

  describe 'a child its parent stops rendering' do
    def flip(host)
      host.perform_action('action' => 'receive', 'messages' => [{ '_action' => 'flip' }])
    end

    it 'is disconnected once, and its late unsubscribe leaves the child shown again alone' do
      host = subscribe(component: 'toggle_host', id: 'toggle') && subscription
      child = subscribe(component: 'counter', id: 'toggled') && subscription
      destroyed = live_connection.get_component('counter/toggled')
      allow(destroyed).to receive(:disconnect).and_call_original

      flip(host)
      flip(host)
      child.unsubscribe_from_channel

      expect(destroyed).to have_received(:disconnect).once
      expect(live_connection.get_component('counter/toggled')).to be_present
      expect(live_connection.get_component('counter/toggled')).not_to equal(destroyed)
    end

    it 'ignores a message the destroyed child sent before the destroy reached it' do
      host = subscribe(component: 'toggle_host', id: 'toggle') && subscription
      child = subscribe(component: 'counter', id: 'toggled') && subscription
      destroyed = live_connection.get_component('counter/toggled')
      allow(destroyed).to receive(:perform_dispatch).and_call_original
      flip(host)
      connection.transmissions.clear

      child.perform_action('action' => 'receive', 'messages' => [{ '_action' => 'increment' }])

      expect(destroyed).not_to have_received(:perform_dispatch)
      expect(transmissions).to eq([{ '_status' => 'destroy' }])
    end

    it 'sends nothing for a message the destroyed child sent once its parent has shown it again' do
      host = subscribe(component: 'toggle_host', id: 'toggle') && subscription
      child = subscribe(component: 'counter', id: 'toggled') && subscription
      flip(host)
      flip(host)
      shown = live_connection.get_component('counter/toggled')
      connection.transmissions.clear

      child.perform_action('action' => 'receive', 'messages' => [{ '_action' => 'increment' }])

      expect(transmissions).to be_empty
      expect(live_connection.get_component('counter/toggled')).to equal(shown)
      expect(shown.count).to eq(0)
    end

    it 'is disconnected when it was destroyed before its parent dropped it' do
      host = subscribe(component: 'toggle_host', id: 'toggle') && subscription
      child = subscribe(component: 'counter', id: 'toggled') && subscription
      destroyed = live_connection.get_component('counter/toggled')
      allow(destroyed).to receive(:disconnect).and_call_original

      destroyed.destroy
      flip(host)
      child.unsubscribe_from_channel

      expect(destroyed).to have_received(:disconnect).once
    end
  end

  describe '#receive' do
    it 'answers a message batch' do
      subscribe(component: 'counter', id: 'c1')
      connection.transmissions.clear

      perform(:receive, messages: [{ '_action' => 'increment' }])

      expect(transmissions.size).to eq(1)
      expect(transmissions.last).to have_key('_refresh')
    end

    it 'transmits an _error instead of raising when there is no component' do
      allow(Rails.error).to receive(:report)
      subscribe(component: 'no_such_component', id: 'c1')
      connection.transmissions.clear

      expect do
        perform(:receive, messages: [{ '_action' => 'increment' }])
      end.not_to raise_error

      expect(transmissions.size).to eq(1)
      expect(transmissions.last['_error']).to include('cannot receive messages')
    end

    it 'transmits an _error instead of raising when an action raises NotImplementedError' do
      allow(Rails.error).to receive(:report)
      subscribe(component: 'counter', id: 'c1')
      connection.transmissions.clear
      component = live_connection.get_component('counter/c1')
      allow(component).to receive(:increment).and_raise(NotImplementedError, 'abstract')

      expect do
        perform(:receive, messages: [{ '_action' => 'increment' }])
      end.not_to raise_error

      expect(transmissions.size).to eq(1)
      expect(transmissions.last['_error']).to include('abstract')
    end

    it 'runs nothing for a component that refused, answering with a destroy' do
      subscribe(component: 'revocable', id: 'r1')
      component = live_connection.get_component('revocable/r1')
      allow(component).to receive(:increment)
      perform(:receive, messages: [{ '_action' => 'leave' }])
      connection.transmissions.clear

      perform(:receive, messages: [{ '_action' => 'increment' }])
      unsubscribe

      expect(component).not_to have_received(:increment)
      expect(transmissions).to eq([{ '_status' => 'destroy' }])
    end

    it 'answers with a destroy and runs nothing for a component whose connect halted' do
      stub_connection(live_connection:, current_user: 'intruder')
      subscribe(component: 'connect_gate', id: 'g1')
      component = subscription.send(:component)
      connection.transmissions.clear

      perform(:receive, messages: [{ '_action' => 'increment' }])

      expect(transmissions).to eq([{ '_status' => 'destroy' }])
      expect(component.count).to eq(0)
    end

    it 'answers with an _error and runs nothing for a component whose connect raised' do
      allow(Rails.error).to receive(:report)
      stub_connection(live_connection:, current_user: 'broken')
      subscribe(component: 'connect_gate', id: 'g1')
      component = subscription.send(:component)
      connection.transmissions.clear

      perform(:receive, messages: [{ '_action' => 'increment' }])

      expect(transmissions.map(&:keys)).to eq([['_error']])
      expect(transmissions.last['_error']).to include('cannot receive messages')
      expect(component.count).to eq(0)
    end

    it 'transmits an _error instead of raising when the connection raises' do
      allow(Rails.error).to receive(:report)
      subscribe(component: 'counter', id: 'c1')
      connection.transmissions.clear
      allow(live_connection).to receive(:receive).and_raise(RuntimeError, 'boom')

      expect do
        perform(:receive, messages: [{ '_action' => 'increment' }])
      end.not_to raise_error

      expect(transmissions.size).to eq(1)
      expect(transmissions.last['_error']).to include('boom')
    end
  end

  describe 'what ActionCable logs for a message' do
    let(:log) { StringIO.new }

    before do
      allow(ActionCable.server.config).to receive(:filter_parameters).and_return([:passw])
      subscribe(component: 'counter', id: 'c1')
      allow(subscription).to receive(:logger).and_return(Logger.new(log))
    end

    it 'filters a form field by its name' do
      perform(:receive,
        messages: [{ '_action' => 'increment', 'params' => 'user%5Bpassword%5D=hunter2&user%5Bname%5D=ann' }])

      expect(log.string).to include('increment', 'ann', '[FILTERED]')
      expect(log.string).not_to include('hunter2')
    end

    it 'filters a reactive write by the variable it sets' do
      perform(:receive, messages: [{ '_action' => '_reactive', 'name' => 'password', 'value' => 'hunter2' }])

      expect(log.string).to include('password', '[FILTERED]')
      expect(log.string).not_to include('hunter2')
    end

    it 'still answers a message it cannot read' do
      connection.transmissions.clear

      perform(:receive, messages: [{ '_action' => 'increment', 'params' => 'a=1&a[b]=2' }])

      expect(log.string).to include('[UNREADABLE]')
      expect(transmissions).not_to be_empty
    end

    it "still answers a message with a name that isn't valid UTF-8" do
      connection.transmissions.clear

      perform(:receive, messages: [{ '_action' => 'increment', 'params' => '%FF=hunter2' }])

      expect(log.string).not_to include('hunter2')
      expect(transmissions).not_to be_empty
    end
  end
end
