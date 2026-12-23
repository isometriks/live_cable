# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Loops inside tag helpers' do
  include LiveCable::Testing

  def mount
    component = live_mount('helper_rows')
    component.clear_broadcasts
    component
  end

  def last_refresh(component)
    component.broadcasts(:_refresh).last[:_refresh].as_json
  end

  # @return [Array<Hash>] Every row-op diff in the refresh, at any depth
  def row_ops(value)
    case value
    when Hash then (value.key?('o') ? [value] : []) + value.values.flat_map { |child| row_ops(child) }
    when Array then value.flat_map { |child| row_ops(child) }
    else []
    end
  end

  it 'renders what the helpers render through Rails' do
    html = live_mount('helper_rows').rendered

    expect(html).to have_css('ul.plain[data-testid="movers"] > li', count: 3)
    expect(html).to have_css('section[data-testid="form-section"] form[data-testid="rows-form"][action="/helper_rows"]')
    expect(html).to have_css('form input[type="hidden"][name="_method"][value="patch"]', visible: :all)
    expect(html).to have_css('div[data-testid="partial-rows"] > p#partial-row-2', text: '2')
  end

  # The authenticity token is masked afresh on every render
  def html(component)
    component.rendered.native.to_html.sub(/name="authenticity_token" value="[^"]+"/, 'TOKEN')
  end

  it 'renders as the plain compile does' do
    structured = html(live_mount('helper_rows'))
    expect(structured).to include('TOKEN')
    allow(LiveCable::Rendering::Compiler).to receive(:new).and_wrap_original do |original, *args, **options|
      original.call(*args, **options, structured: false)
    end
    LiveCable::Rendering::Partial::CACHE.clear

    expect(html(live_mount('helper_rows'))).to eq(structured)
  ensure
    LiveCable::Rendering::Partial::CACHE.clear
  end

  it 'sends a reordering of the rows inside tag.ul as a move, and nothing else' do
    component = mount

    component.perform(:rotate)

    refresh = last_refresh(component)
    expect(row_ops(refresh['p']).flat_map { |diff| diff['o'] }).to include(%w[m 1 3])
    expect(refresh.to_s).not_to include('<ul', 'Row 2 title')
  end

  it 'appends a new row to the loop inside the helper and to the live partial loop' do
    component = mount

    component.perform(:add)

    ops = row_ops(last_refresh(component)['p']).flat_map { |diff| diff['o'] }
    expect(ops.map { |op| op.take(2) }).to include(%w[a 4], %w[a partial-row-4])
  end

  it "sends the helper's open tag alone when its attributes change" do
    component = mount

    component.perform(:shade)

    refresh = last_refresh(component).to_s
    expect(refresh).to include('<ul class=\\"dark\\" data-testid=\\"movers\\">')
    expect(refresh).not_to include('Row 1 title')
  end

  it 'renders the form_with in a branch of the helper through Rails when the branch flips' do
    component = mount

    2.times { component.perform(:toggle_form) }

    expect(component.rendered).to have_css('form[data-testid="rows-form"] input[name="_method"]', visible: :all)
  end

  it 'renders a helper that holds only a live partial that may render nothing' do
    mounted = live_mount('helper_note')

    expect(mounted.rendered).to have_no_css('b')

    mounted.perform(:toggle)

    expect(mounted.rendered).to have_css('p > b', text: 'on')
    expect(mounted.rendered).to have_field('title')

    mounted.perform(:toggle)

    expect(mounted.rendered).to have_no_css('b, input[name=title]')
  end
end
