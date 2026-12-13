# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'A list whose rows are only child components', type: :system, js: true do
  def order
    all('[data-testid="stack"] > li').map { |li| li['data-testid'] }
  end

  before do
    visit '/card_stack'
    expect(page).to have_selector('[data-live-id-value="3"][data-live-status-value="subscribed"]')
    find('[data-testid="card-bump-2"]').click
    expect(page).to have_css('[data-testid="card-bump-2"]', text: 'bumps 1')
    find('[data-testid="card-note-1"]').set('typed')
    # A rebuild and morph of the list would take this off again
    page.execute_script("document.querySelector('[data-testid=\"stack\"]').setAttribute('data-touched', '')")
  end

  it 'moves the children in place, with their state' do
    find('[data-testid="rotate"]').click

    expect(page).to have_css('[data-testid="stack"] > li:last-child[data-testid="card-1"]')
    expect(order).to eq(%w[card-2 card-3 card-1])
    expect(page).to have_css('[data-testid="stack"][data-touched]')
    expect(find('[data-testid="card-bump-2"]')).to have_text('bumps 1')
    expect(find('[data-testid="card-note-1"]').value).to eq('typed')
  end

  it 'inserts a new child in place, which then works on its own' do
    find('[data-testid="prepend"]').click

    expect(page).to have_css('[data-testid="stack"] > li:first-child[data-testid="card-4"]')
    expect(page).to have_css('[data-testid="stack"][data-touched]')
    expect(page).to have_selector('[data-live-id-value="4"][data-live-status-value="subscribed"]')

    find('[data-testid="card-bump-4"]').click

    expect(page).to have_css('[data-testid="card-bump-4"]', text: 'bumps 1')
    expect(find('[data-testid="card-bump-2"]')).to have_text('bumps 1')
    expect(find('[data-testid="card-note-1"]').value).to eq('typed')
  end

  it 'removes a child in place' do
    find('[data-testid="drop"]').click

    expect(page).to have_no_css('[data-testid="card-1"]')
    expect(order).to eq(%w[card-2 card-3])
    expect(page).to have_css('[data-testid="stack"][data-touched]')
    expect(find('[data-testid="card-bump-2"]')).to have_text('bumps 1')
  end
end
