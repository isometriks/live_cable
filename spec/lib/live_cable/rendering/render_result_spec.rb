# frozen_string_literal: true

require 'rails_helper'

RSpec.describe LiveCable::Rendering::RenderResult do
  def result(parts, children = {})
    described_class.new('counter/a', parts, 'live/counter').tap { |render| render.child_results = children }
  end

  it 'sends changed parts by index when asked to, in its inline children too' do
    child = result([nil, nil, 'child'])

    json = result([nil, 'one', nil], { 'counter/b' => child }).as_json(sparse: true)

    expect(json[:p]).to eq('1' => 'one')
    expect(json[:c]['counter/b'][:p]).to eq('2' => 'child')
  end

  it 'sends no parts at all when only a child changed' do
    json = result([nil, nil], { 'counter/b' => result(['child']) }).as_json(sparse: true)

    expect(json).not_to have_key(:p)
    expect(json[:c]['counter/b'][:p]).to eq(['child'])
  end

  it 'pads unchanged parts with nil otherwise' do
    json = result([nil, 'one'], { 'counter/b' => result([nil, 'child']) }).as_json

    expect(json[:p]).to eq([nil, 'one'])
    expect(json[:c]['counter/b'][:p]).to eq([nil, 'child'])
  end
end
