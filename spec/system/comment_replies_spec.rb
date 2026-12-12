# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'A hidden field a script set in a form a reply answers', type: :system, js: true do
  before do
    visit '/comment_replies'
    expect(page).to have_selector('[data-live-component-value="comment_replies"][data-live-status-value="subscribed"]')
  end

  it 'posts the second comment at the top level after the first was a reply' do
    find('[data-testid="reply-1"]').click
    find('[data-testid="body"]').fill_in(with: 'A reply')
    find('[data-testid="post"]').click
    expect(page).to have_css('[data-testid="comment"]', text: 'A reply (reply to 1)')
    expect(page).to have_no_css('[live-loading]')

    find('[data-testid="body"]').fill_in(with: 'Top level')
    find('[data-testid="post"]').click

    expect(page).to have_css('[data-testid="comment"]', count: 3)
    last = all('[data-testid="comment"]').last.text.sub(/\s*Reply\z/, '')
    expect(last).to eq('Top level (reply to none)')
  end
end
