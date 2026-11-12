# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'An id repeated inside and outside a collection stream', type: :system, js: true do
  def row_values = page.evaluate_script("Array.from(document.querySelectorAll('li input'), input => input.value)")

  it "leaves the rows' elements where they are when the other element comes and goes" do
    visit '/composer'
    expect(page).to have_css('[data-live-status-value="subscribed"]')

    click_button 'Compose'
    expect(page).to have_css('[data-testid="composer"] #message_body')
    expect(row_values).to eq(['Message 1', 'Message 2'])

    click_button 'Compose'
    expect(page).to have_no_css('[data-testid="composer"]')
    expect(row_values).to eq(['Message 1', 'Message 2'])
  end
end
