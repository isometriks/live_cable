# frozen_string_literal: true

require 'rails_helper'
require 'live_cable/testing'

RSpec.describe "The authenticity tokens in a component's forms" do
  include LiveCable::Testing

  # A socket opened from a page that rendered a form, which put the secret in the session
  let(:session) { ActionController::TestSession.new(_csrf_token: SecureRandom.urlsafe_base64(32)) }

  def mount_list
    env = Rack::MockRequest.env_for('/cable', 'rack.session' => session)
    live_mount('removable_rows', connection: LiveCable::Connection.new(ActionDispatch::Request.new(env)))
  end

  def tokens(component)
    component.rendered.all('input[name="authenticity_token"]', visible: :all).map(&:value)
  end

  it 'stay the same across renders, so an unchanged row is not sent again' do
    list = mount_list
    before = tokens(list)
    list.clear_broadcasts

    list.perform(:rename, id: 2, name: 'renamed')

    expect(tokens(list)).to eq(before)
    expect(before.uniq.size).to eq(3)
    frame = list.broadcasts(:_refresh).sole[:_refresh].to_json
    expect(frame).to include('renamed')
    expect(frame).not_to include('authenticity_token')
  end

  it 'differ from one connection to the next' do
    first, second = Array.new(2) { mount_list }

    expect(tokens(first)).not_to eq(tokens(second))
  end
end
