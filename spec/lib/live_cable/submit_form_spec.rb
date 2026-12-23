# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'LiveCable::Testing#submit_form' do
  include LiveCable::Testing

  let(:form) { live_mount('order_form') }

  # @param fields [Hash]
  # @param button [String, nil]
  # @return [Hash] the order the action received
  def submitted(fields = {}, button: nil)
    form.submit_form(:save, fields, button:)
    form.received.to_h['order'].to_h
  end

  it 'sends the fields as the form holds them' do
    expect(submitted).to eq(
      'token' => 'abc', 'name' => 'Ann', 'notes' => "Leave it\nat the door", 'gift' => '0', 'extras' => ['bag'],
      'speed' => 'slow', 'size' => 's', 'days' => ['mon'], 'code' => 'ten'
    )
    expect(form.received.to_h).to include('order_id' => '7')
    expect(form.received.to_h).not_to include('then')
  end

  it 'sends what the user fills in, picks and checks' do
    order = submitted(
      { order: { name: 'Bo', notes: 'Ring twice', gift: true, extras: %w[card], speed: 'fast', size: 'Large',
                 days: %w[mon tue] } }
    )

    expect(order).to include(
      'name' => 'Bo', 'notes' => 'Ring twice', 'gift' => '1', 'extras' => ['card'], 'speed' => 'fast',
      'size' => 'Large', 'days' => %w[mon tue]
    )
  end

  it 'takes names as the form writes them' do
    expect(submitted({ 'order[name]' => 'Bo', 'order[extras][]' => [] })).to include('name' => 'Bo')
    expect(form.received.to_h['order'].to_h).not_to include('extras')
  end

  it 'sends the button pressed' do
    submitted(button: 'Save and add another')

    expect(form.received.to_h).to include('then' => 'another')
  end

  it 'raises for what a user could not do' do
    expect { submitted({ order: { nmae: 'Bo' } }) }.to raise_error(LiveCable::Error, /no field named "order\[nmae\]"/)
    expect do
      submitted({ order: { locked: 'y' } })
    end.to raise_error(LiveCable::Error, /no field named "order\[locked\]"/)
    expect { submitted({ order: { size: 'XL' } }) }.to raise_error(LiveCable::Error, /doesn't offer XL, only s, Large/)
    expect { submitted(button: 'Delete') }.to raise_error(LiveCable::Error, /no submit button "Delete"/)
  end

  it 'takes the fields without braces' do
    form.submit_form(:save, order: { name: 'Bo' })

    expect(form.received.to_h['order'].to_h).to include('name' => 'Bo')
  end

  it "finds a form that is the component's root, and not a child's" do
    host = live_mount('root_form_host')
    child = live_mount('root_form')

    child.submit_form(:save, title: 'Milk')

    expect(child.saved.to_h).to eq('title' => 'Milk')
    expect { host.submit_form(:save) }.to raise_error(LiveCable::Error, /found 0/)
  end

  it 'sends nothing for a listbox with nothing picked' do
    child = live_mount('root_form', sizes: true)

    child.submit_form(:save)

    expect(child.saved.to_h).to eq('title' => '')
  end

  it 'raises unless one form of the component has the action' do
    expect { form.submit_form(:remove) }.to raise_error(LiveCable::Error, /live-form="remove".*found 0/)
    expect { form.submit_form(:search) }.to raise_error(LiveCable::Error, /found 2/)
  end
end
