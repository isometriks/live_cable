# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'after_reactive' do
  include LiveCable::Testing

  let(:box) { live_mount('filter_bar') }

  it "runs after a client's write, in order, and only for its variables" do
    box.set_reactive(:query, 'tea')
    box.set_reactive(:sort, 'price')

    expect(box.calls.to_a).to eq(['tidy', 'note query', 'note sort'])
  end

  it 'sends what it changes in the one render that answers the write' do
    box.clear_broadcasts

    box.set_reactive(:query, ' tea ')

    expect(box.broadcasts(:_refresh).size).to eq(1)
    expect(box.rendered).to have_css('[data-testid="found"]', exact_text: 'tea by name, page 1')
  end

  it "doesn't run for the component's own writes" do
    box.perform(:clear)

    expect(box.calls.to_a).to be_empty
    expect(box.page).to eq(3)
  end

  it 'takes a condition' do
    box.set_reactive(:query, 'quiet')

    expect(box.calls.to_a).to eq(['tidy'])
  end

  it "doesn't run when before_dispatch halts the write" do
    halting = Class.new(Live::FilterBar) do
      before_dispatch { throw :abort }
      def self.name = 'Live::FilterBar'
    end
    component = halting.new('halted')

    component.perform_dispatch(LiveCable::Dispatch.new(:reactive, :query, value: 'tea'))

    expect(component.calls.to_a).to be_empty
  end
end
