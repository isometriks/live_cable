# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'A child its parent moves while its form waits on a reply', type: :system, js: true do
  before do
    visit '/comment_threads'
    expect(page).to have_selector('[data-live-id-value="thread-c"][data-live-status-value="subscribed"]')
    find('[data-testid="reverse"]').click
    find('[data-testid="body-c"]').set('Great point')
    find('[data-testid="post-c"]').click
  end

  it 'keeps its Post button disabled through the move' do
    expect(page).to have_css('li:last-child [data-testid="posts-a"]')
    expect(page).to have_css('[data-testid="posts-c"]', text: '0 posts')
    expect(find('[data-testid="post-c"]')).to be_disabled
  end

  it 'clears what was posted on the reply' do
    expect(page).to have_css('li:last-child [data-testid="posts-a"]')
    expect(page).to have_css('[data-testid="posts-c"]', text: '1 posts')
    expect(page).to have_no_css('[live-loading]')
    expect(find('[data-testid="body-c"]').value).to eq('')
  end
end
