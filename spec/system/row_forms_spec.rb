# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Rows of forms with a hidden field named id', type: :system, js: true do
  it 'keeps one form per row after a render' do
    visit '/row_forms'
    expect(page).to have_selector('[data-live-id-value="rows"][data-live-status-value="subscribed"]')

    find('[data-testid="label-2"]').set('B')
    find('[data-testid="save-2"]').click

    expect(page).to have_css('[data-testid="shown-2"]', text: 'B')
    expect(all('li').map { |li| li.all('form').size }).to eq([1, 1, 1])
    expect(all('input[name="label"]').map(&:value)).to eq(%w[a B c])
  end
end
