# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Fields the user has typed into', type: :system, js: true do
  before do
    visit '/draft_form'
    expect(page).to have_selector('[data-live-status-value="subscribed"]', wait: 5)
    find('[data-testid="description"]').fill_in(with: 'Logo design')
    find('[data-testid="price"]').fill_in(with: '450')
  end

  it 'keep what was typed through a render another action caused' do
    click_button 'Tick'

    expect(page).to have_css('[data-testid="ticks"]', text: '1', wait: 5)
    expect(find('[data-testid="description"]').value).to eq('Logo design')
    expect(find('[data-testid="price"]').value).to eq('450')
  end

  it 'keep what was typed through the reply to an action button inside their form' do
    click_button 'Recalculate'

    expect(page).to have_css('[data-testid="ticks"]', text: '1', wait: 5)
    expect(find('[data-testid="description"]').value).to eq('Logo design')
    expect(find('[data-testid="price"]').value).to eq('450')
  end

  it 'take what the server renders on the reply to their own form' do
    click_button 'Save'

    expect(page).to have_css('[data-testid="saved"]', text: '1', wait: 5)
    expect(find('[data-testid="description"]').value).to eq('')
    expect(find('[data-testid="price"]').value).to eq('')
  end
end
