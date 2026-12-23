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
end
