# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'A component with a .html.erb template' do
  include LiveCable::Testing

  it 'keeps its own updates when its parent changes' do
    host = live_mount('plain_erb_host')
    child = host.subscribe_child('plain_erb/child')
    child.perform(:increment)

    host.perform(:retitle)

    expect(host.rendered).to have_css('[data-testid="title"]', exact_text: 'a!')
    expect(host.rendered).to have_css('[data-testid="count-value"]', exact_text: '1')
  end

  it 'shows the components in it, and what they change' do
    shelf = live_mount('plain_shelf')
    counter = shelf.subscribe_child('counter/shelved')
    counter.perform(:increment)

    shelf.perform(:retitle)

    expect(shelf.rendered).to have_css('[data-testid="title"]', exact_text: 'a!')
    expect(shelf.rendered).to have_css('[data-testid="counter-value"]', exact_text: '1')
  end

  it 'lets go of a component it no longer renders' do
    shelf = live_mount('plain_shelf')

    shelf.perform(:close)

    expect(shelf.connection.get_component('counter/shelved')).to be_nil
  end
end
