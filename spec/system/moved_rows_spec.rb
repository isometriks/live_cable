# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'A row the fast path moves', type: :system, js: true do
  before do
    visit '/row_mover'
    expect(page).to have_selector('[data-live-component-value="row_mover"][data-live-status-value="subscribed"]')
  end

  def rotate
    # A script's click leaves focus where it is
    page.execute_script("document.querySelector('[data-testid=\"mover-rotate\"]').click()")
    expect(page).to have_css('[data-testid="movers"] > li:last-child[data-testid="mover-1"]')
  end

  it 'keeps its iframe loaded' do
    frame = "document.querySelector('[data-testid=\"mover-frame-1\"]').contentWindow"
    page.execute_script("#{frame}.marker = 'loaded once'")

    rotate

    expect(page.evaluate_script("#{frame}.marker")).to eq('loaded once')
  end

  it 'keeps focus and the selection in its field, without blurring it' do
    page.execute_script(<<~JS)
      const input = document.querySelector('[data-testid="mover-input-1"]')
      window.blurs = 0
      input.addEventListener('blur', () => window.blurs++)
      input.focus()
      input.setSelectionRange(4, 9, 'backward')
    JS

    rotate

    state = page.evaluate_script(<<~JS)
      (() => {
        const input = document.querySelector('[data-testid="mover-input-1"]')
        return [document.activeElement === input, input.selectionStart, input.selectionEnd, input.selectionDirection, window.blurs]
      })()
    JS
    expect(state).to eq([true, 4, 9, 'backward', 0])
  end
end
