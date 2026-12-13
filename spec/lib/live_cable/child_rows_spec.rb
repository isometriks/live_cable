# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'A loop whose body is only a live(...) call' do
  include LiveCable::Testing

  def placeholder(live_id)
    %(<LiveCable child-live-id="#{live_id}"></LiveCable>)
  end

  def loop_node(refresh)
    refresh[:_refresh].as_json['p'].grep(Hash).first
  end

  def last_refresh(component)
    component.broadcasts(:_refresh).last[:_refresh].as_json
  end

  def mount
    stack = live_mount('card_stack')
    stack.clear_broadcasts
    stack
  end

  it 'keys its rows by the child components they render' do
    stack = live_mount('card_stack')

    expect(loop_node(stack.broadcasts(:_refresh).first)['k']).to eq(%w[stack_card/1 stack_card/2 stack_card/3])
  end

  it 'sends a new child as one prepended row with its render, and no other row' do
    stack = mount

    stack.perform(:prepend)

    refresh = last_refresh(stack)
    expect(refresh['p'].grep(Hash).first).to eq('o' => [['p', 'stack_card/4', [placeholder('stack_card/4')]]])
    expect(refresh['c'].keys).to eq(['stack_card/4'])
  end

  it 'sends a reordering as a move' do
    stack = mount

    stack.perform(:rotate)

    refresh = last_refresh(stack)
    expect(refresh.except('h')).to eq('p' => [nil, { 'o' => [%w[m stack_card/1 stack_card/3]] }, nil])
  end

  it 'sends a removed child as its key' do
    stack = mount

    stack.perform(:drop_first)

    expect(last_refresh(stack)['p'].grep(Hash).first).to eq('o' => [%w[d stack_card/1]])
  end

  it 'sends a child whose props changed as its own render, with no row op' do
    stack = mount
    stack.subscribe_child('stack_card/1')

    stack.perform(:rename_first)

    refresh = last_refresh(stack)
    expect(refresh['p'].compact).to eq([])
    expect(refresh['c'].keys).to eq(['stack_card/1'])
  end

  it 'keeps the children and their state through a reordering' do
    stack = live_mount('card_stack')
    card = stack.subscribe_child('stack_card/2')
    card.perform(:bump)

    stack.perform(:rotate)
    stack.perform(:prepend)

    expect(stack.rendered.all('li').map { |li| li['data-testid'] }).to eq(%w[card-4 card-2 card-3 card-1])
    expect(stack.rendered).to have_css('[data-testid="card-bump-2"]', text: 'bumps 1')
  end
end
