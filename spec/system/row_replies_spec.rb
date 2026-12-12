# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Replies that only change rows', type: :system, js: true do
  before do
    visit '/idea_board'
    expect(page).to have_selector('[data-live-component-value="idea_search"][data-live-status-value="subscribed"]')
    # A rebuild and morph of the board would take this off again
    page.execute_script("document.querySelector('[data-testid=\"ideas\"]').setAttribute('data-touched', '')")
  end

  it 'patch the voted row in place' do
    find('[data-testid="vote-1"]').click

    expect(page).to have_css('[data-testid="vote-1"]', text: 'votes 2')
    expect(page).to have_no_css('[live-loading]')
    expect(page).to have_css('[data-testid="ideas"][data-touched]')
  end

  it 'show both votes when the second is clicked before the first is answered' do
    find('[data-testid="vote-1"]').click
    find('[data-testid="vote-2"]').click

    expect(page).to have_css('[data-testid="vote-2"]', text: 'votes 2')
    expect(page).to have_no_css('[live-loading]')
    expect(page).to have_css('[data-testid="vote-1"]', text: 'votes 2')
  end

  it 'clear the form they answer, its checkbox and select included' do
    find('[data-testid="new-title"]').fill_in(with: 'Third')
    find('[data-testid="urgent"]').check
    find('[data-testid="visibility"]').find('option', text: 'Private').select_option
    find('[data-testid="add"]').click

    expect(page).to have_css('[data-testid="title"]', text: 'Third')
    expect(page).to have_no_css('[live-loading]')
    expect(find('[data-testid="new-title"]').value).to eq('')
    expect(find('[data-testid="urgent"]')).not_to be_checked
    expect(find('[data-testid="visibility"]').value).to eq('public')
    expect(page).to have_css('[data-testid="ideas"][data-touched]')
  end

  it 'leave what is typed into an inline child while its own update is on its way' do
    find('[data-testid="vote-1"]').click
    find('[data-testid="query"]').send_keys('widg')

    expect(page).to have_css('[data-testid="vote-1"]', text: 'votes 2')
    expect(page).to have_css('[data-testid="length"]', text: '4 characters')
    expect(page).to have_no_css('[live-loading]')
    expect(find('[data-testid="query"]').value).to eq('widg')
    expect(page).to have_css('[data-testid="ideas"][data-touched]')
  end
end
