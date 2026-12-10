# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typing while the server pushes a render', type: :system, js: true do
  before do
    visit '/chat_test'
  end

  { 'an input' => 'draft', 'a textarea' => 'note' }.each do |kind, name|
    it "keeps what was typed into #{kind} since the last send, and sends it" do
      find_field("#{name}-input").send_keys('hel')
      expect(page).to have_selector("[data-testid=\"#{name}\"]", text: 'hel', wait: 5)

      find_field("#{name}-input").send_keys('lo')
      ActionCable.server.broadcast(Live::ChatTest::STREAM_NAME, { text: 'Hi there' })

      expect(page).to have_selector('li', text: 'Hi there', wait: 5)
      expect(page).to have_field("#{name}-input", with: 'hello')
      expect(page).to have_selector("[data-testid=\"#{name}\"]", text: 'hello', wait: 5)
    end
  end

  it 'clears a field whose pending update a click sends, when the action resets it' do
    find_field('draft-input').send_keys('Buy milk')
    click_button 'Post'

    expect(page).to have_selector('li', text: 'Buy milk', wait: 5)
    expect(page).to have_field('draft-input', with: '')
  end

  it 'keeps what was typed while its own update was on its way, and sends it' do
    find_field('slow-draft-input').send_keys('hel')
    expect(page).to have_selector('[data-testid="slow-draft-input"][live-loading]', wait: 5)

    find_field('slow-draft-input').send_keys('lo')

    expect(page).to have_selector('[data-testid="slow-draft"]', text: 'hello', wait: 5)
    expect(page).to have_field('slow-draft-input', with: 'hello')
  end

  it 'keeps what was typed into a field the template renders no value for through its own reply' do
    find_field('search-input').send_keys('ru')

    expect(page).to have_selector('[data-testid="search"]', text: 'ru', wait: 5)
    expect(page).to have_no_selector('[data-testid="search-input"][live-loading]', wait: 5)
    expect(page).to have_field('search-input', with: 'ru')
  end
end
