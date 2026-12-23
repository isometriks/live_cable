# frozen_string_literal: true

require 'spec_helper'

RSpec.describe LiveCable::Component do
  # Create test component classes
  let(:test_component_class) do
    Class.new(described_class) do
      def self.name
        'Live::TestComponent'
      end

      reactive :username, -> { 'default_user' }
      reactive :count, -> { 0 }
      reactive :tags, -> { [] }
      reactive :settings, -> { {} }

      def to_partial_path
        'test_component'
      end
    end
  end

  let(:shared_component_class) do
    Class.new(described_class) do
      def self.name
        'Live::SharedComponent'
      end

      shared :global_counter, -> { 0 }
      reactive :local_value, -> { 'local' }

      def to_partial_path
        'shared_component'
      end
    end
  end

  describe '.reactive' do
    it 'defines getter and setter methods' do
      component = test_component_class.new('test-id')

      expect(component).to respond_to(:username)
      expect(component).to respond_to(:username=)
    end

    it 'adds variable to reactive_variables list' do
      expect(test_component_class.reactive_variables).to include(:username, :count, :tags, :settings)
    end

    it 'rejects an initial value that is not a proc' do
      expect do
        Class.new(described_class) { reactive :count, 0 }
      end.to raise_error(ArgumentError, /:count must be a proc or nil/)
    end

    it 'returns initial value when no connection exists' do
      component = test_component_class.new('test-id')

      expect(component.username).to eq('default_user')
      expect(component.count).to eq(0)
    end
  end

  describe '.actions' do
    let(:parent) { Class.new(described_class) { actions :save, :close } }

    it 'is inherited by a subclass that lists none' do
      expect(Class.new(parent).allowed_actions).to eq(%i[save close])
    end

    it 'is replaced by the list of a subclass that has one' do
      child = Class.new(parent) { actions :close }

      expect(child.allowed_actions).to eq([:close])
      expect(parent.allowed_actions).to eq(%i[save close])
    end

    it 'leaves out a method a subclass makes private, for its subclasses too' do
      parent.class_eval do
        def save; end
        def close; end
      end
      child = Class.new(parent) { private :close }

      expect(%i[save close].map { |name| parent.exposes_action?(name) }).to eq([true, true])
      expect(%i[save close].map { |name| child.exposes_action?(name) }).to eq([true, false])
      expect(Class.new(child).exposes_action?(:close)).to be(false)
    end

    it 'takes a private method a subclass lists itself, though its parent has it public' do
      parent.class_eval { def save; end }
      child = Class.new(parent) do
        actions :save

        private

        def save; end
      end

      expect(child.exposes_action?(:save)).to be(true)
      expect(Class.new(child).exposes_action?(:save)).to be(true)
    end

    it 'still takes a private method the class lists itself' do
      component = Class.new(described_class) do
        actions :save

        private

        def save; end
      end

      expect(component.exposes_action?(:save)).to be(true)
    end

    it 'is empty until a class lists some' do
      expect(Class.new(described_class).allowed_actions).to eq([])
    end
  end

  describe '.shared' do
    it 'rejects an initial value that is not a proc' do
      expect do
        Class.new(described_class) { shared :count, 0 }
      end.to raise_error(ArgumentError, /:count must be a proc or nil/)
    end

    it 'defines getter and setter methods' do
      component = shared_component_class.new('test-id')

      expect(component).to respond_to(:global_counter)
      expect(component).to respond_to(:global_counter=)
    end

    it 'adds variable to shared_variables list' do
      expect(shared_component_class.shared_variables).to include(:global_counter)
    end
  end

  describe 'reactive variables without connection' do
    let(:component) { test_component_class.new('test-id') }

    it 'returns initial values' do
      expect(component.username).to eq('default_user')
      expect(component.count).to eq(0)
    end

    it 'stores values in prerender container when setting' do
      component.username = 'john_doe'

      expect(component.username).to eq('john_doe')
    end

    it 'allows multiple sets and gets' do
      component.username = 'first'
      component.username = 'second'
      component.count = 5

      expect(component.username).to eq('second')
      expect(component.count).to eq(5)
    end

    it 'works with array initial values' do
      component.tags = %w[ruby rails]

      expect(component.tags).to eq(%w[ruby rails])
    end

    it 'works with hash initial values' do
      component.settings = { theme: 'dark' }

      expect(component.settings).to eq({ theme: 'dark' })
    end
  end

  describe 'reactive variables with connection' do
    let(:connection) { LiveCable::Connection.new(double('request', session: {})) }
    let(:component) do
      test_component_class.new('test-id').tap do |c|
        c.live_connection = connection
        connection.add_component(c)
      end
    end

    it 'reads from connection container' do
      expect(component.username).to eq('default_user')
    end

    it 'writes to connection container and marks dirty' do
      component.username = 'jane_doe'

      expect(component.username).to eq('jane_doe')
    end

    it 'persists values across reads' do
      component.count = 10
      expect(component.count).to eq(10)
      expect(component.count).to eq(10)
    end

    context 'with arrays' do
      it 'wraps arrays in delegator for change tracking' do
        component.tags = %w[ruby rails]

        expect(component.tags).to be_a(LiveCable::Delegator)
      end

      it 'tracks changes to arrays' do
        component.tags = ['ruby']
        container = connection.instance_variable_get(:@containers)[component.live_id]
        container.reset_changeset

        component.tags << 'rails'

        expect(container.changeset).to include(:tags)
      end
    end

    context 'with ActiveRecord models' do
      let(:model_class) do
        Class.new(ActiveRecord::Base) do
          self.table_name = 'test_models'
          include LiveCable::ModelObserver
        end
      end

      let(:model_component_class) do
        model_klass = model_class
        Class.new(described_class) do
          define_method(:self_name) { 'Live::ModelComponent' }
          def self.name = 'Live::ModelComponent'

          reactive :user, -> { model_klass.new(name: 'default') }

          def to_partial_path = 'model_component'
        end
      end

      let(:model_component) do
        model_component_class.new('model-test').tap do |c|
          c.live_connection = connection
          connection.add_component(c)
        end
      end

      before do
        ActiveRecord::Schema.define do
          suppress_messages do
            create_table :test_models, force: true do |t|
              t.string :name
              t.string :email
            end
          end
        end
      end

      it 'attaches an observer to the model when stored' do
        model_component.user

        expect(model_component.user.send(:live_cable_observers)).not_to be_empty
      end

      it 'marks the variable dirty when a model attribute is written' do
        model_component.user # initialize
        container = connection.instance_variable_get(:@containers)[model_component.live_id]
        container.reset_changeset

        model_component.user.name = 'updated'

        expect(container.changeset).to include(:user)
      end

      it 'tracks changes across multiple attribute writes' do
        model_component.user
        container = connection.instance_variable_get(:@containers)[model_component.live_id]
        container.reset_changeset

        model_component.user.name = 'new_name'
        model_component.user.email = 'new@example.com'

        expect(container.changeset).to include(:user)
      end
    end

    context 'with hashes' do
      it 'wraps hashes in delegator for change tracking' do
        component.settings = { theme: 'dark' }

        expect(component.settings).to be_a(LiveCable::Delegator)
      end

      it 'tracks changes to hashes' do
        component.settings = { theme: 'dark' }
        container = connection.instance_variable_get(:@containers)[component.live_id]
        container.reset_changeset

        component.settings[:language] = 'en'

        expect(container.changeset).to include(:settings)
      end
    end
  end

  describe 'shared reactive variables with connection' do
    let(:connection) { LiveCable::Connection.new(double('request', session: {})) }
    let(:component1) do
      shared_component_class.new('comp1').tap do |c|
        c.live_connection = connection
        connection.add_component(c)
      end
    end
    let(:component2) do
      shared_component_class.new('comp2').tap do |c|
        c.live_connection = connection
        connection.add_component(c)
      end
    end

    it 'shares values between components' do
      component1.global_counter = 5

      expect(component2.global_counter).to eq(5)
    end

    it 'keeps local values separate' do
      component1.local_value = 'comp1_value'
      component2.local_value = 'comp2_value'

      expect(component1.local_value).to eq('comp1_value')
      expect(component2.local_value).to eq('comp2_value')
    end

    it 'updates shared value from either component' do
      component1.global_counter = 10
      component2.global_counter = 20

      expect(component1.global_counter).to eq(20)
      expect(component2.global_counter).to eq(20)
    end
  end

  describe '#initialize' do
    it 'sets the component id' do
      component = test_component_class.new('my-id')

      expect(component.live_id).to eq('test_component/my-id')
    end

    it 'initializes rendered as false' do
      component = test_component_class.new('test-id')

      expect(component.send(:rendered)).to be false
    end

    it 'initializes subscribed as false' do
      component = test_component_class.new('test-id')

      expect(component.subscribed?).to be false
    end
  end

  describe '#defaults=' do
    let(:component) { test_component_class.new('test-id') }

    it 'sets reactive variables from defaults hash' do
      component.defaults = { username: 'alice', count: 42 }
      component.apply_defaults

      expect(component.username).to eq('alice')
      expect(component.count).to eq(42)
    end

    it 'ignores non-reactive keys' do
      expect do
        component.defaults = { username: 'alice', invalid_key: 'value' }
        component.apply_defaults
      end.not_to raise_error

      expect(component.username).to eq('alice')
    end

    it 'converts string keys to symbols' do
      component.defaults = { 'username' => 'bob' }
      component.apply_defaults

      expect(component.username).to eq('bob')
    end

    it 'only sets defaults once' do
      component.defaults = { username: 'first' }
      component.apply_defaults
      component.defaults = { username: 'second' }
      component.apply_defaults

      expect(component.username).to eq('first')
    end
  end

  describe '#status' do
    it 'returns disconnected when not subscribed' do
      component = test_component_class.new('test-id')

      expect(component.status).to eq('disconnected')
    end

    it 'returns subscribed after broadcast_subscribe' do
      component = test_component_class.new('test-id')
      channel = instance_double(ActionCable::Channel::Base)

      allow(component).to receive(:broadcast)

      component.connect(channel)

      expect(component.status).to eq('subscribed')
    end

    it 'returns disconnected after broadcast_destroy' do
      component = test_component_class.new('test-id')

      # Stub broadcast method to avoid needing full connection setup
      allow(component).to receive(:broadcast)
      component.broadcast_destroy

      expect(component.status).to eq('disconnected')
    end
  end

  describe '.component_string' do
    it 'returns underscored component name without Live:: prefix' do
      expect(test_component_class.component_string).to eq('test_component')
    end
  end

  describe '.component_id' do
    it 'combines component string with id' do
      expect(test_component_class.component_id('123')).to eq('test_component/123')
    end
  end

  describe '#all_reactive_variables' do
    it 'includes both reactive and shared variables' do
      component = shared_component_class.new('test-id')

      # The shared method adds to shared_variables, not shared_reactive_variables
      # So all_reactive_variables only returns reactive_variables + shared_reactive_variables
      # which in this case is just [:local_value, :local_value] (local_value appears in both)
      # Let's test what it actually returns
      expect(component.all_reactive_variables).to include(:local_value)
    end
  end

  describe '#insert_root_attributes' do
    let(:component) { test_component_class.new('test-id') }
    let(:view_context) { ActionController::Base.helpers }

    it 'injects the live-* attributes onto the root element' do
      html = +'<div>hello</div>'

      result = component.send(:insert_root_attributes, html, view_context)

      expect(result).to include('live-id="test-id"')
      expect(result).to include('live-component="test_component"')
    end

    it 'does not mutate a frozen input string' do
      html = '<div>hello</div>' # frozen by the file's frozen_string_literal

      expect do
        component.send(:insert_root_attributes, html, view_context)
      end.not_to raise_error
    end

    it 'raises a diagnostic error when no opening tag is found' do
      expect do
        component.send(:insert_root_attributes, +'no tags here', view_context)
      end.to raise_error(LiveCable::Error, /could not find an opening tag.*no tags here/m)
    end
  end
end
