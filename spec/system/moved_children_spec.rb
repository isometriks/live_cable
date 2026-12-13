# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'A child component moved from one loop to another', type: :system, js: true do
  it 'keeps its element, what was typed into it and its state' do
    visit '/card_board'
    expect(page).to have_selector('[data-live-id-value="2"][data-live-status-value="subscribed"]')
    find('[data-testid="card-bump-2"]').click
    expect(page).to have_css('[data-testid="card-bump-2"]', text: 'bumps 1')
    find('[data-testid="card-note-2"]').set('half-written note')
    page.execute_script("document.querySelector('[data-testid=\"card-2\"]').liveCableSpec = 'original'")

    find('[data-testid="finish-2"]').click

    expect(page).to have_css('[data-testid="done"] > [data-testid="card-2"]:last-child')
    expect(page).to have_no_css('[live-loading]')
    expect(page.evaluate_script("document.querySelector('[data-testid=\"card-2\"]').liveCableSpec")).to eq('original')
    expect(find('[data-testid="card-note-2"]').value).to eq('half-written note')

    find('[data-testid="card-bump-2"]').click

    expect(page).to have_css('[data-testid="done"] [data-testid="card-bump-2"]', text: 'bumps 2')
  end

  it 'keeps focus in its field, without blurring it' do
    visit '/card_board'
    expect(page).to have_selector('[data-live-id-value="2"][data-live-status-value="subscribed"]')
    page.execute_script(<<~JS)
      const input = document.querySelector('[data-testid="card-note-2"]')
      window.blurs = 0
      input.addEventListener('blur', () => window.blurs++)
      input.focus()
    JS

    # A script's click leaves focus where it is
    page.execute_script("document.querySelector('[data-testid=\"finish-2\"]').click()")

    expect(page).to have_css('[data-testid="done"] > [data-testid="card-2"]:last-child')
    state = page.evaluate_script(<<~JS)
      [document.activeElement === document.querySelector('[data-testid="card-note-2"]'), window.blurs]
    JS
    expect(state).to eq([true, 0])
  end
end
