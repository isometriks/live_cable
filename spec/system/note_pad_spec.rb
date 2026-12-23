# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Asking before an action, and what follows one', type: :system, js: true do
  before do
    visit '/note_pad'
    expect(page).to have_css('[data-live-status-value="subscribed"]')
  end

  it 'sends a live-confirm action only once the user agrees' do
    dismiss_confirm('Remove milk?') { click_button 'Remove milk' }
    accept_confirm('Remove eggs?') { click_button 'Remove eggs' }

    expect(page).to have_no_css('li', text: 'eggs')
    expect(page).to have_css('li', text: 'milk')
  end

  it 'sends which button submitted a form' do
    fill_in 'note', with: 'bread'
    click_button 'Add another'
    expect(page).to have_css('li', text: 'bread')
    expect(page).to have_field('note')

    fill_in 'note', with: 'jam'
    click_button 'Add and close'
    expect(page).to have_css('li', text: 'jam')
    expect(page).to have_no_field('note')
  end

  it 'focuses the live-focus element a reply adds, but none as the page loads' do
    expect(page).to have_no_css('[live-focus]:focus')

    click_button 'Add and close'
    expect(page).to have_css('button:focus', text: 'Reopen')

    click_button 'Reopen'
    expect(page).to have_css('input[name="note"]:focus')
  end
end
