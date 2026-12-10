# frozen_string_literal: true

require 'rails_helper'

RSpec.describe LiveCable::DefaultsSigner do
  let(:component) { 'counter' }
  let(:id) { 'c1' }

  it 'round-trips signed defaults bound to a component and id' do
    blob = described_class.sign({ count: 5, step: 2 }, component, id)

    expect(described_class.verify(blob, component, id)).to eq('count' => 5, 'step' => 2)
  end

  # The client compares blobs to tell whether a component's defaults changed
  it 'signs the same defaults to the same blob whatever order they were given in' do
    expect(described_class.sign({ count: 5, step: 2 }, component, id)).
      to eq(described_class.sign({ 'step' => 2, count: 5 }, component, id))
  end

  it 'signs equal nested hashes to the same blob whatever order their keys were given in' do
    one = { filters: { a: 1, b: { y: 2, z: 3 } }, rows: [{ id: 1, name: 'x' }] }
    two = { filters: { b: { z: 3, y: 2 }, a: 1 }, rows: [{ name: 'x', id: 1 }] }

    expect(described_class.sign(one, component, id)).to eq(described_class.sign(two, component, id))
  end

  # ActionCable repeats the blob in every frame's identifier
  it 'signs a component with no defaults into fewer than 100 bytes' do
    expect(described_class.sign({}, 'chat', 'lobby').bytesize).to be < 100
  end

  it 'returns an empty hash for a blank blob' do
    expect(described_class.verify(nil, component, id)).to eq({})
    expect(described_class.verify('', component, id)).to eq({})
  end

  it 'returns an empty hash for a blob that is not a string' do
    expect(described_class.verify({ 'count' => 5 }, component, id)).to eq({})
    expect(described_class.verify([1], component, id)).to eq({})
    expect(described_class.verify(5, component, id)).to eq({})
  end

  it 'rejects a tampered blob' do
    blob = described_class.sign({ count: 5 }, component, id)
    tampered = "#{blob}x"

    expect(described_class.verify(tampered, component, id)).to eq({})
  end

  it "doesn't verify a blob for one component and id as another pair whose joined names read the same" do
    blob = described_class.sign({ count: 5 }, 'counter', 'deep/1')

    expect(described_class.verify(blob, 'counter/deep', '1')).to eq({})
  end

  context 'with a blob a 0.5 server signed, bound to the joined live id' do
    def legacy_blob(live_id, defaults)
      described_class.send(:verifier).
        generate({ 'live_id' => live_id, 'defaults' => defaults }, purpose: described_class::PURPOSE)
    end

    it 'still verifies it when only one way of reading the live id names a component' do
      expect(described_class.verify(legacy_blob('counter/c1', { 'count' => 5 }), 'counter', 'c1')).to eq('count' => 5)
    end

    it 'still verifies it for a component with no id or an id that starts with a slash' do
      expect(described_class.verify(legacy_blob('counter/', { 'count' => 5 }), 'counter', '')).to eq('count' => 5)
      expect(described_class.verify(legacy_blob('counter//x', { 'count' => 5 }), 'counter', '/x')).to eq('count' => 5)
    end

    it 'keeps it and a 0.6 blob apart' do
      verifier = described_class.send(:verifier)

      expect(verifier.verified(legacy_blob('counter/c1', { 'count' => 5 }))).to be_nil
      expect(verifier.verified(described_class.sign({ count: 5 }, 'counter', 'c1'), purpose: described_class::PURPOSE)).
        to be_nil
    end

    it 'keeps them apart for an app that keeps metadata in the legacy envelope' do
      previous = ActiveSupport::Messages::Metadata.use_message_serializer_for_metadata
      ActiveSupport::Messages::Metadata.use_message_serializer_for_metadata = false

      expect(described_class.verify(legacy_blob('counter/c1', { 'count' => 5 }), 'counter', 'c1')).to eq('count' => 5)
      expect(described_class.verify(described_class.sign({ count: 5 }, 'counter', 'c1'), 'counter', 'c1')).
        to eq('count' => 5)
    ensure
      ActiveSupport::Messages::Metadata.use_message_serializer_for_metadata = previous
    end

    it "verifies it neither way when the live id reads as two components' ids" do
      blob = legacy_blob('counter/deep/1', { 'count' => 5 })

      expect(described_class.verify(blob, 'counter', 'deep/1')).to eq({})
      expect(described_class.verify(blob, 'counter/deep', '1')).to eq({})
    end
  end

  it 'rejects a blob bound to a different live_id (no replay onto another component)' do
    blob = described_class.sign({ count: 5 }, component, id)

    expect(described_class.verify(blob, 'counter', 'other')).to eq({})
  end

  it 'signs the JSON form of each default' do
    blob = described_class.sign({ at: Time.utc(2026, 1, 1), kind: :open }, component, id)

    expect(described_class.verify(blob, component, id)).to eq('at' => '2026-01-01T00:00:00.000Z', 'kind' => 'open')
  end

  it 'reads a default holding a json_class key back as a hash' do
    stub_const('JsonCreatable', Class.new { def self.json_create(_) = new })
    blob = described_class.sign({ filters: { 'json_class' => 'JsonCreatable' } }, component, id)

    expect(described_class.verify(blob, component, id)).to eq('filters' => { 'json_class' => 'JsonCreatable' })
  end

  it 'reads a date-like default back as a string though ActiveSupport parses JSON times' do
    allow(ActiveSupport).to receive(:parse_json_times).and_return(true)
    blob = described_class.sign({ day: '2026-01-01', at: Time.utc(2026, 1, 1) }, component, id)

    expect(described_class.verify(blob, component, id)).to eq('day' => '2026-01-01', 'at' => '2026-01-01T00:00:00.000Z')
  end

  it 'signs markup in a default as itself, not as escapes' do
    blob = described_class.sign({ q: '<a&b>' }, component, id)

    expect(Base64.urlsafe_decode64(blob.split('--').first)).to include('<a&b>')
  end

  describe '.round_trip' do
    before { allow(LiveCable).to receive(:warn_once) }

    it 'returns the defaults as the client will send them back' do
      round_tripped = described_class.round_trip({ kind: :open, filters: { page: 1 } }, Live::Counter)

      expect(round_tripped).to eq('kind' => 'open', 'filters' => { 'page' => 1 })
    end

    it 'orders nested keys as the verified blob does' do
      defaults = { filters: { b: 2, a: { z: 1, y: 2 } }, rows: [{ name: 'x', id: 1 }] }
      verified = described_class.verify(described_class.sign(defaults, component, id), component, id)

      round_tripped = described_class.round_trip(defaults, Live::Counter)

      expect(round_tripped['filters'].keys).to eq(%w[a b])
      expect(round_tripped['filters']['a'].keys).to eq(%w[y z])
      expect(round_tripped['rows'].first.keys).to eq(%w[id name])
      expect(round_tripped.inspect).to eq(verified.inspect)
    end

    it 'warns about a default that is not JSON-native' do
      described_class.round_trip({ count: 1, kind: :open }, Live::Counter)

      expect(LiveCable).to have_received(:warn_once).once
      expect(LiveCable).to have_received(:warn_once).with(/Live::Counter default :kind \(Symbol\)/)
    end

    it 'stays quiet about JSON-native defaults' do
      described_class.round_trip({ 'count' => 1, step: 2.5, tags: ['a'], meta: { 'a' => nil } }, Live::Counter)

      expect(LiveCable).not_to have_received(:warn_once)
    end

    it 'refuses any other default that is not JSON-native, naming what it holds' do
      allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new('production'))

      pair = Struct.new(:a)

      [[Object.new, Object], [pair.new(1), pair], [Set[1], Set], [[1, 1..2], Range]].each do |value, held|
        message = "Live::Counter default :value (#{value.class}) is or holds an object (#{held}) that isn't JSON-native"

        expect { described_class.round_trip({ count: 1, value: }, Live::Counter) }.
          to raise_error(ArgumentError, /\A#{Regexp.escape(message)}/)
      end
    end

    it 'accepts permitted params, alone or in a Hash, as a Hash of what they hold' do
      allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new('production'))
      filters = ActionController::Parameters.new(status: 'open', page: 2, other: 'x').permit(:status, :page)

      permitted = { 'status' => 'open', 'page' => 2 }

      expect(described_class.round_trip({ filters:, query: { filters: } }, Live::Counter)).
        to eq('filters' => permitted, 'query' => { 'filters' => permitted })
    end

    it 'refuses params that are not permitted, saying to permit them' do
      allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new('production'))
      filters = ActionController::Parameters.new(status: 'open')

      expect { described_class.round_trip({ query: { filters: } }, Live::Counter) }.
        to raise_error(ArgumentError, /holds ActionController::Parameters that aren't permitted/)
    end

    it 'accepts times, dates and other numbers, which round-trip as their JSON form' do
      at = Time.utc(2026, 1, 1)
      defaults = { at:, zone: at.in_time_zone, on: Date.new(2026, 1, 2), price: BigDecimal('1.5'), wait: 5.minutes }

      expect(described_class.round_trip(defaults, Live::Counter)).to eq(
        'at' => '2026-01-01T00:00:00.000Z', 'zone' => '2026-01-01T00:00:00.000Z', 'on' => '2026-01-02',
        'price' => '1.5', 'wait' => 300
      )
    end

    context 'with a record' do
      include LiveCable::Testing

      let(:user) { User.create!(name: 'Ann') }

      before do
        ActiveRecord::Schema.define do
          suppress_messages do
            create_table :signer_users, force: true do |t|
              t.string :name
            end
          end
        end

        stub_const('User', Class.new(ActiveRecord::Base) { self.table_name = 'signer_users' })
      end

      it 'refuses it in every environment, naming the component, the key and the class' do
        allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new('production'))

        expect { described_class.round_trip({ count: 1, user: }, Live::Counter) }.
          to raise_error(ArgumentError, /\ALive::Counter default :user \(User\) .* Pass its id/)
      end

      it 'refuses one inside an Array or Hash, and a relation' do
        [[user], { 'owner' => user }, { team: [1, user] }, User.all].each do |value|
          expect { described_class.round_trip({ value: }, Live::Counter) }.
            to raise_error(ArgumentError, /default :value \(#{Regexp.escape(value.class.to_s)}\)/)
        end
      end

      it 'refuses one inside a Struct, a Set or a plain object, in every environment' do
        allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new('production'))
        presenter = Class.new { def initialize(user) = @user = user }

        [Struct.new(:user).new(user), Set[user], presenter.new(user), { cards: [Set[user]] }].each do |value|
          expect { described_class.round_trip({ value: }, Live::Counter) }.
            to raise_error(ArgumentError, /default :value \(#{Regexp.escape(value.class.to_s)}\) .* Pass/)
        end
      end

      it 'refuses one behind a delegator, as component code reads a reactive variable' do
        tracked = ->(kind) { live_mount('default_kind', kind:).component.kind }

        [
          [tracked.call(user), 'User'],
          [tracked.call([user]), 'Array'],
          [tracked.call({ 'owner' => user }), 'Hash'],
          [[tracked.call(user)], 'Array'],
          [SimpleDelegator.new(user), 'User'],
        ].each do |value, class_name|
          expect { described_class.round_trip({ value: }, Live::Counter) }.
            to raise_error(ArgumentError, /default :value \(#{class_name}\)/)
        end
      end

      it 'fails the page load of a top-level component' do
        template = "<%= live('default_kind', id: 'k1', kind: user) %>"

        expect { ApplicationController.render(inline: template, locals: { user: }) }.
          to raise_error(ActionView::Template::Error, /default :kind \(User\)/)
      end

      it 'fails the page load of a top-level component given an object holding one, in production too' do
        allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new('production'))
        template = "<%= live('default_kind', id: 'k1', kind: card) %>"
        card = Struct.new(:user, :title).new(user, 'Profile')

        expect { ApplicationController.render(inline: template, locals: { card: }) }.
          to raise_error(ActionView::Template::Error, /default :kind \(.*\) is or holds an object/)
      end

      it 'leaves a record passed to live_mount as it is' do
        expect(live_mount('default_kind', kind: user).kind.name).to eq('Ann')
      end
    end
  end

  describe 'the writable bypass it prevents' do
    # Live::Counter marks only :step writable; :count is server-only.
    it 'ignores tampered defaults, leaving non-writable variables untouched' do
      component = Live::Counter.new('c1')

      # A value the client fabricated (not signed by the server)
      component.defaults = described_class.verify('not-a-valid-blob', component.class.component_string, component.id)
      component.apply_defaults

      expect(component.count).to eq(0)
    end

    it 'still applies legitimately signed server defaults' do
      component = Live::Counter.new('c1')
      blob = described_class.sign({ count: 99 }, component.class.component_string, component.id)

      component.defaults = described_class.verify(blob, component.class.component_string, component.id)
      component.apply_defaults

      expect(component.count).to eq(99)
    end
  end
end
