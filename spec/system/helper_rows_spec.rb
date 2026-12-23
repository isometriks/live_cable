# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Rows of a loop inside tag.ul', type: :system, js: true do
  before do
    visit '/helper_rows'
    expect(page).to have_selector('[data-live-component-value="helper_rows"][data-live-status-value="subscribed"]')
  end

  def rotate
    # A script's click leaves focus where it is
    page.execute_script("document.querySelector('[data-testid=\"mover-rotate\"]').click()")
    expect(page).to have_css('[data-testid="movers"] > li:last-child[data-testid="mover-1"]')
  end

  it 'moves a row in place, keeping its iframe loaded and its field focused' do
    frame = "document.querySelector('[data-testid=\"mover-frame-1\"]').contentWindow"
    page.execute_script("#{frame}.marker = 'loaded once'")
    page.execute_script(<<~JS)
      const input = document.querySelector('[data-testid="mover-input-1"]')
      window.blurs = 0
      input.addEventListener('blur', () => window.blurs++)
      input.focus()
    JS

    rotate

    expect(page.evaluate_script("#{frame}.marker")).to eq('loaded once')
    expect(page.evaluate_script(<<~JS)).to eq([true, 0])
      [document.activeElement === document.querySelector('[data-testid="mover-input-1"]'), window.blurs]
    JS
  end

  it 'keeps what was typed in a form_with row that moves' do
    find('[data-testid="line-1"]').set('typed')

    rotate

    expect(page).to have_css('[data-testid="rows-form"] p:last-of-type#line-1')
    expect(find('[data-testid="line-1"]').value).to eq('typed')
  end

  it "adds a row and updates the helper's own attributes" do
    find('[data-testid="mover-add"]').click
    expect(page).to have_css('[data-testid="movers"] > li', count: 4)
    expect(page).to have_css('[data-testid="partial-rows"] > p', count: 4)

    find('[data-testid="mover-shade"]').click
    expect(page).to have_css('ul.dark[data-testid="movers"] > li', count: 4)
  end
end
