# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'A select whose options are the rows of a keyed loop', type: :system, js: true do
  def rename_largest(label)
    10.times do
      ActionCable.server.broadcast('sizes', label)
      return if page.has_css?('option', text: label, wait: 1)
    end

    raise "the page never showed #{label}"
  end

  it 'keeps the option the user picked when another one updates' do
    visit '/size_picker'
    expect(page).to have_css('[data-live-status-value="subscribed"]')
    find('[data-testid="size"]').select('Medium')

    rename_largest('Extra large')

    expect(find('[data-testid="size"]').value).to eq('m')
  end
end
