# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'A list that loads more as its end scrolls into view', type: :system, js: true do
  it 'fills the screen, waits for a scroll, and stops at the last row' do
    visit '/long_list'

    expect(page).to have_css('li', minimum: 15)
    expect(page).to have_no_css('[live-loading]')
    filled = all('li').size
    expect(filled).to be < Live::LongList::TOTAL

    page.scroll_to(:bottom)
    expect(page).to have_css('li', minimum: filled + 1)

    Live::LongList::TOTAL.times do
      break if has_css?('li', count: Live::LongList::TOTAL, wait: 0.2)

      page.scroll_to(:bottom)
    end

    expect(page).to have_no_content('Loading more')
    expect(page).to have_css('[data-testid="loads"]', exact_text: '11')
  end
end
