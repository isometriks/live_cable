# frozen_string_literal: true

require 'spec_helper'

RSpec.describe LiveCable::Container do
  let(:container) { described_class.new }

  describe '#[]=' do
    it 'stores values in the container' do
      container[:username] = 'john_doe'

      expect(container[:username]).to eq('john_doe')
    end

    context 'with arrays' do
      it 'wraps array values in a Delegator' do
        container[:tags] = %w[ruby rails]

        expect(container[:tags]).to be_a(LiveCable::Delegator)
        expect(container[:tags].to_a).to eq(%w[ruby rails])
      end

      it 'adds observer to wrapped arrays' do
        container[:tags] = %w[ruby rails]
        container[:tags] << 'rspec'

        expect(container.changeset).to include(:tags)
      end
    end

    context 'with hashes' do
      it 'wraps hash values in a Delegator' do
        container[:settings] = { theme: 'dark' }

        expect(container[:settings]).to be_a(LiveCable::Delegator)
        expect(container[:settings][:theme]).to eq('dark')
      end

      it 'adds observer to wrapped hashes' do
        container[:settings] = { theme: 'dark' }
        container[:settings][:language] = 'en'

        expect(container.changeset).to include(:settings)
      end
    end

    context 'with unsupported types' do
      it 'stores strings without wrapping' do
        container[:name] = 'John'

        expect(container[:name]).to eq('John')
        expect(container[:name]).not_to be_a(LiveCable::Delegator)
      end

      it 'stores numbers without wrapping' do
        container[:count] = 42

        expect(container[:count]).to eq(42)
        expect(container[:count]).not_to be_a(LiveCable::Delegator)
      end
    end

    context 'with existing Delegator' do
      it 'does not double-wrap delegators' do
        delegator = LiveCable::Delegator.new(['ruby'])
        container[:tags] = delegator

        expect(container[:tags]).to be(delegator)
      end
    end

    context 'with a copy of a stored value' do
      it 'tracks mutations of an array replaced by its own dup' do
        container[:items] = %w[ruby]
        container[:items] = container[:items].dup
        container.reset_changeset

        container[:items] << 'rails'

        expect(container.changeset).to eq([:items])
      end

      it 'tracks nested mutations of an array replaced by its own dup' do
        container[:items] = [{ done: false }]
        container[:items] = container[:items].dup
        container.reset_changeset

        container[:items][0][:done] = true

        expect(container.changeset).to eq([:items])
      end

      it 'tracks mutations of a hash replaced by its own dup' do
        container[:settings] = { theme: 'light' }
        container[:settings] = container[:settings].dup
        container.reset_changeset

        container[:settings][:theme] = 'dark'

        expect(container.changeset).to eq([:settings])
      end

      it 'tracks mutations of a clone(freeze: false)' do
        container[:items] = %w[ruby]
        container[:items] = container[:items].clone(freeze: false)
        container.reset_changeset

        container[:items] << 'rails'

        expect(container.changeset).to eq([:items])
      end
    end

    context 'with a copy of a stored model' do
      let(:model_class) do
        Class.new(ActiveRecord::Base) do
          self.table_name = 'cloned_todos'
          include LiveCable::ModelObserver
        end
      end

      before do
        ActiveRecord::Schema.define do
          suppress_messages do
            create_table(:cloned_todos, force: true) { |t| t.string :title }
          end
        end

        container[:todo] = model_class.create!(title: 'a')
        container.reset_changeset
      end

      it 'clones the record with freeze: false, tracking writes through the copy that shares its attributes' do
        copy = container[:todo].clone(freeze: false)

        copy.title = 'b'

        expect(container.changeset).to eq([:todo])
      end

      it 'leaves a dup of the record untracked' do
        copy = container[:todo].dup

        copy.title = 'b'

        expect(container.changeset).to be_empty
      end

      it 'tracks writes through becomes, which shares the attributes too' do
        stub_const('ClonedTodo', model_class)
        stub_const('SpecialTodo', Class.new(ClonedTodo))

        container[:todo].becomes(SpecialTodo).update!(title: 'b')

        expect(container.changeset).to eq([:todo])
      end

      it 'tracks writes through becomes inside a method of the model' do
        stub_const('ClonedTodo', model_class)
        stub_const('SpecialTodo', Class.new(ClonedTodo))
        model_class.define_method(:promote!) { becomes(SpecialTodo).update!(title: 'promoted') }

        container[:todo].promote!

        expect(container.changeset).to eq([:todo])
      end

      it 'tracks writes through becomes on a record in a reactive Array' do
        stub_const('ClonedTodo', model_class)
        stub_const('SpecialTodo', Class.new(ClonedTodo))
        container[:todos] = [model_class.create!(title: 'a')]
        container.reset_changeset

        container[:todos].first.becomes(SpecialTodo).update!(title: 'b')

        expect(container.changeset).to eq([:todos])
      end
    end

    context 'when reassigning a key' do
      it 'removes the observer from the old value' do
        container[:tags] = %w[ruby rails]
        old_delegator = container[:tags]

        container[:tags] = %w[elixir phoenix]
        container.reset_changeset

        old_delegator << 'new_item'
        expect(container.changed?).to be false
      end
    end
  end

  describe 'moving values between variables' do
    before do
      container[:todos] = [{ title: 'a' }, { title: 'b' }]
      container[:done] = []
      container[:selection] = {}
    end

    {
      'appended with <<' => ->(c) { c[:done] << c[:todos].first },
      'assigned inside a new array' => ->(c) { c[:done] = [c[:todos].first] },
      'concatenated with +' => ->(c) { c[:done] = c[:done] + [c[:todos].first] },
      'appended as a dup' => ->(c) { c[:done] << c[:todos].first.dup },
    }.each do |route, move|
      it "marks only the destination when an element #{route} is mutated through it" do
        move.call(container)
        container[:todos].delete_at(0)
        container.reset_changeset

        container[:done].first[:starred] = true

        expect(container.changeset).to eq([:done])
      end
    end

    it 'marks only the destination when an element stored in a hash is mutated through it' do
      container[:selection][:item] = container[:todos].first
      container.reset_changeset

      container[:selection][:item][:starred] = true

      expect(container.changeset).to eq([:selection])
    end

    {
      'appended with <<' => [->(c) { c[:done] << c[:todos].first }, [:done, 0]],
      'concatenated from a frozen array' => [->(c) { c[:done].concat([c[:todos].first].freeze) }, [:done, 0]],
      'assigned inside a new array' => [->(c) { c[:done] = [c[:todos].first] }, [:done, 0]],
      'assigned inside a nested hash' => [->(c) { c[:done] = [{ todo: c[:todos].first }] }, [:done, 0, :todo]],
      'stored in a hash' => [->(c) { c[:selection][:item] = c[:todos].first }, %i[selection item]],
      'merged into a hash' => [->(c) { c[:selection].merge!(item: c[:todos].first) }, %i[selection item]],
    }.each do |route, (move, (variable, *path))|
      it "stores the plain element when it is #{route}" do
        move.call(container)

        stored = container[variable].__getobj__.dig(*path)

        expect(stored).to be_instance_of(Hash).and equal(container[:todos].__getobj__.first)
      end
    end

    it 'stores plain keys, in order, when a Hash keyed by elements is assigned' do
      container[:selection] = container[:todos].each_with_object({}) { |todo, titles| titles.store(todo, todo[:title]) }

      keys = container[:selection].__getobj__.keys

      expect(keys).to all(be_instance_of(Hash))
      expect(keys).to eq([{ title: 'a' }, { title: 'b' }])
    end

    it 'leaves a value with nothing to unwrap as it was given' do
      todos = [{ title: 'c' }].freeze

      container[:done] = todos

      expect(container[:done].__getobj__).to equal(todos)
    end

    it 'marks the destination when a moved element is mutated inside each' do
      container[:done] << container[:todos].first
      container.reset_changeset

      container[:done].each { |todo| todo[:starred] = true }

      expect(container.changeset).to eq([:done])
    end
  end

  describe '#mark_dirty' do
    it 'adds variable to the changeset' do
      container.mark_dirty(:username)

      expect(container.changeset).to include(:username)
    end

    it 'adds multiple variables to the changeset' do
      container.mark_dirty(:username, :email, :age)

      expect(container.changeset).to contain_exactly(:username, :email, :age)
    end

    it 'keeps changeset unique when marking same variable multiple times' do
      container.mark_dirty(:username)
      container.mark_dirty(:username)

      expect(container.changeset).to eq([:username])
    end
  end

  describe '#marked_since' do
    it 'lists the names marked since a mark count, already pending or not' do
      container.mark_dirty(:username, :email)
      mark = container.marks

      container.mark_dirty(:email)
      container.mark_dirty(:age)

      expect(container.marked_since(mark)).to contain_exactly(:email, :age)
      expect(container.marked_since(container.marks)).to be_empty
    end
  end

  describe '#changed?' do
    it 'returns false when changeset is empty' do
      expect(container.changed?).to be false
    end

    it 'returns true when changeset has items' do
      container.mark_dirty(:username)

      expect(container.changed?).to be true
    end
  end

  describe '#reset_changeset' do
    it 'clears the changeset' do
      container.mark_dirty(:username, :email)
      container.reset_changeset

      expect(container.changeset).to be_empty
      expect(container.changed?).to be false
    end

    it 'does not affect stored values' do
      container[:username] = 'john_doe'
      container.reset_changeset

      expect(container[:username]).to eq('john_doe')
    end
  end

  describe '#observer' do
    it 'returns an Observer instance' do
      expect(container.observer).to be_a(LiveCable::Observer)
    end

    it 'returns the same observer instance on multiple calls' do
      observer1 = container.observer
      observer2 = container.observer

      expect(observer1).to be(observer2)
    end
  end

  describe '#cleanup' do
    it 'removes only this containers observer from delegated values' do
      container[:tags] = %w[ruby rails]
      delegator = container[:tags]
      observer = container.observer

      # Verify observer is attached
      observers = delegator.instance_variable_get(:@live_cable_observers)
      expect(observers[:tags]).to include(observer)

      container.cleanup

      # Verify this specific observer reference is removed
      observers = delegator.instance_variable_get(:@live_cable_observers)
      expect(observers[:tags]).not_to include(observer)
    end

    it 'does not remove observers from other containers' do
      # Create two containers sharing the same array
      shared_array = %w[ruby rails]

      container[:tags] = shared_array
      container2 = described_class.new
      container2[:tags] = container[:tags] # Share the delegator

      observer1 = container.observer
      observer2 = container2.observer

      # Both observers should be attached
      delegator = container[:tags]
      observers = delegator.instance_variable_get(:@live_cable_observers)
      expect(observers[:tags]).to include(observer1, observer2)

      # Clean up first container
      container.cleanup

      # Only observer1 should be removed, observer2 should remain
      observers = delegator.instance_variable_get(:@live_cable_observers)
      expect(observers[:tags]).not_to include(observer1)
      expect(observers[:tags]).to include(observer2)
    end

    it 'clears the container data' do
      container[:username] = 'john_doe'
      container[:tags] = %w[ruby rails]

      container.cleanup

      expect(container).to be_empty
    end

    it 'clears the changeset' do
      container.mark_dirty(:username, :email)

      container.cleanup

      expect(container.changeset).to be_empty
    end

    it 'clears the observer reference' do
      _observer = container.observer

      container.cleanup

      expect(container.instance_variable_get(:@observer)).to be_nil
    end

    it 'handles cleanup when no delegators are present' do
      container[:username] = 'john_doe'
      container[:count] = 42

      expect { container.cleanup }.not_to raise_error
    end

    context 'when the container shared a value that another variable keeps deriving from' do
      def observers_of(value) = value.send(:live_cable_observers).transform_values(&:size).select { |_, n| n.positive? }

      def cycle_children(parent, times)
        times.times do
          child = described_class.new
          child[:rows] = parent[:items]
          parent[:items] = parent[:items].sort
          child.cleanup
        end
      end

      it "doesn't pass its observer on to values derived after the cleanup" do
        parent = described_class.new
        parent[:items] = [3, 1, 2]

        cycle_children(parent, 50)

        expect(observers_of(parent[:items])).to eq(items: 1, rows: 1)
      end

      it 'drops its observer the first time the value changes' do
        parent = described_class.new
        parent[:items] = [3, 1, 2]
        cycle_children(parent, 50)

        parent[:items] << 4

        expect(observers_of(parent[:items])).to eq(items: 1)
        expect(parent.changeset).to include(:items)
      end
    end
  end
end
