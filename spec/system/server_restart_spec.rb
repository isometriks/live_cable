# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'A server restart', type: :system, js: true do
  it 'brings components back within a few seconds, not at the connection monitor’s next poll' do
    visit '/counter'
    expect(page).to have_selector('[data-live-status-value="subscribed"]', wait: 5)

    ActionCable.server.restart
    expect(page).to have_selector('[data-live-status-value="disconnected"]', wait: 5)

    expect(page).to have_selector('[data-live-status-value="subscribed"]', wait: 4)
    click_button 'increment-button'
    expect(page).to have_selector('[data-testid="counter-value"]', text: '1', wait: 5)
  end
end
