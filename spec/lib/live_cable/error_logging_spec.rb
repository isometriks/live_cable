# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'An error in a component' do
  include LiveCable::Testing

  let(:log) { StringIO.new }

  before do
    allow(LiveCable).to receive(:logger).and_return(Logger.new(log))
    allow(Rails.error).to receive(:report)
  end

  # @param method [Symbol] the counter's method that raises
  # @return [LiveCable::Testing::TestComponent]
  def failing_counter(method)
    live_mount('counter', raise_errors: false).tap do |counter|
      allow(counter.component).to receive(method).and_raise(RuntimeError, 'boom')
    end
  end

  it 'is logged and reported with the action that raised it' do
    counter = failing_counter(:increment)

    counter.perform(:increment)

    live_id = counter.component.live_id
    expect(log.string).to include("[LiveCable] RuntimeError in Live::Counter#increment (#{live_id}): boom")
    expect(Rails.error).to have_received(:report).
      with(a_kind_of(RuntimeError), context: { component: 'Live::Counter', live_id:, action: 'increment' })
  end

  it 'keeps an action name the client made up on one line' do
    live_mount('counter', raise_errors: false).perform("x\nE, ERROR -- : forged")

    expect(log.string).to include('Unauthorized action: x?E, ERROR -- : forged')
  end

  it 'is logged when a render raises it' do
    counter = failing_counter(:render)

    counter.perform(:increment)

    expect(log.string).to include("RuntimeError in Live::Counter (#{counter.component.live_id}): boom")
  end
end
