# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Backtraces of errors raised in a .live.erb template' do
  include LiveCable::Testing

  template = 'app/views/live/lp_boom.html.live.erb'

  def raised(at)
    boom = live_mount('lp_boom')
    boom.perform(:explode, at:)
  rescue StandardError => e
    e
  else
    raise 'expected the render to raise'
  end

  # The template lines in the backtrace, outermost last, without the repeats
  # of the frames around one line of code. A part method's own frame points
  # at the first line of its tag or block.
  def template_lines(lines)
    lines.grep(/\.live\.erb:/).map { |line| line[%r{app/views/\S+?:\d+}] }.chunk_while { |a, b| a == b }.map(&:first)
  end

  {
    'template' => ["#{template}:4"],
    'multi-line' => ["#{template}:11", "#{template}:10"],
    'branch' => ["#{template}:14", "#{template}:13"],
    'top' => ['app/views/live/lp_boom/_top.html.live.erb:3', "#{template}:3"],
    'inner' => [
      'app/views/live/lp_boom/_inner.html.live.erb:3',
      'app/views/live/lp_boom/_outer.html.live.erb:2',
      "#{template}:5",
    ],
    'b' => ['app/views/live/lp_boom/_item.html.live.erb:3', "#{template}:7"],
  }.each do |at, lines|
    it "points at #{lines.first} for a raise there" do
      error = raised(at)

      expect(error.backtrace.first).to include(lines.first)
      expect(template_lines(error.backtrace)).to eq(lines)
    end
  end

  it 'keeps the backtrace locations in step with the backtrace' do
    error = raised('inner')

    expect(error.backtrace_locations.map(&:to_s)).to eq(error.backtrace)
    expect(error.backtrace_locations.first).to have_attributes(
      path: Rails.root.join('app/views/live/lp_boom/_inner.html.live.erb').to_s, lineno: 3
    )
  end

  it "leaves no frame in LiveCable's generated code" do
    expect(raised('inner').backtrace.grep(/render_part_/)).to be_empty
  end

  it 'shows the partial in the error box' do
    boom = live_mount('lp_boom', raise_errors: false)

    boom.perform(:explode, at: 'inner')

    expect(boom.broadcasts(:_error).last[:_error]).to include('_inner.html.live.erb:3:in')
  end

  it 'reports the error to Rails.error with the partial in its backtrace' do
    reported = []
    subscriber = Class.new { define_method(:report) { |error, **| reported << error } }.new
    Rails.error.subscribe(subscriber)
    boom = live_mount('lp_boom', raise_errors: false)

    boom.perform(:explode, at: 'b')

    expect(reported.last.backtrace.first).to include('_item.html.live.erb:3')
  ensure
    Rails.error.unsubscribe(subscriber)
  end

  it 'names the template line of a Ruby syntax error' do
    identifier = Rails.root.join('app/views/live/broken.html.live.erb').to_s
    source = "<div>\n  <p>x</p>\n  <%= foo(1, %>\n</div>\n"
    broken = ActionView::Template.new(source, identifier, LiveCable::Rendering::Handler,
      locals: [], format: :html, virtual_path: 'live/broken')
    view = ApplicationController.new.view_context
    partial = broken.render(view, {})

    expect { partial.for_component(Live::LpBoom.new('page'), view) }.to raise_error(SyntaxError) do |error|
      expect(error.message).to start_with("#{identifier}:3: ")
    end
  end

  describe 'on a page load' do
    def page_error(at)
      boom = Live::LpBoom.new('page')
      boom.mode = at
      view = ApplicationController.new.view_context
      boom.render_in(view)
    rescue StandardError => e
      e
    end

    it 'points at the partial' do
      error = page_error('inner')

      expect(template_lines(error.backtrace)).to eq([
        'app/views/live/lp_boom/_inner.html.live.erb:3',
        'app/views/live/lp_boom/_outer.html.live.erb:2',
        "#{template}:5",
      ])
    end

    it "gives Rails' error page the partial's source" do
      wrapper = ActionDispatch::ExceptionWrapper.new(Rails.backtrace_cleaner, page_error('top'))

      expect(wrapper.application_trace.first.to_s).to start_with('app/views/live/lp_boom/_top.html.live.erb:3')
      expect(wrapper.source_extracts.first).to include(line_number: 3)
      expect(wrapper.source_extracts.first[:code][3]).to include("raise 'top boom'")
    end
  end
end
