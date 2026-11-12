# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'An element that focuses itself as a render adds it', type: :system, js: true do
  it 'keeps the focus, though the button that brought it is still on the page' do
    visit '/focus_test'
    expect(page).to have_css('[data-live-status-value="subscribed"]')

    click_button 'Edit'

    expect(page).to have_css('[data-testid="name"]')
    expect(page).to have_css('[data-testid="name"]:focus')
  end
end
