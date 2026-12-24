# frozen_string_literal: true

require 'rails_helper'

# A .live.erb template runs as one method per part, and an update runs only
# some of them, but each template here must read as one ERB method would. After
# every action, the page patched from the broadcasts is compared with a fresh
# render of the same state, and with the source compiled by Rails' own ERB.
#
# Left out, as they are documented to differ: instance variables, def and yield
# in a template, and concat inside a control block.
RSpec.describe 'A .live.erb template compared with plain ERB' do
  include LiveCable::Testing

  # Compiled ERB writes to @output_buffer; this is always the view's current one
  buffer_class = Class.new do
    delegate :safe_append=, :append=, :safe_expr_append=, to: :output_buffer
    delegate_missing_to :output_buffer

    def initialize(view_context)
      @view_context = view_context
    end

    def output_buffer = @view_context.output_buffer
  end

  # self for the plain ERB method: the reactive variables are its locals, and
  # any other name is the component's, then the view's
  scope_class = Class.new do
    attr_reader :component

    define_method(:initialize) do |component, view_context|
      @component = component
      @view_context = view_context
      @output_buffer = buffer_class.new(view_context)
    end

    def run(source, locals)
      names = locals.keys.map { |name| "#{name} = local_assigns[:#{name}];" }.join
      singleton_class.class_eval("def template(local_assigns); #{names} #{source}\nend", __FILE__, __LINE__)
      @view_context.with_output_buffer(ActionView::OutputBuffer.new) { template(locals) }.to_s
    end

    def render(...) = @view_context.render(...)

    def method_missing(name, ...)
      return @view_context.public_send(name, ...) unless component.respond_to?(name)

      @view_context.live_cable_unwrap(component.public_send(name, ...))
    end

    def respond_to_missing?(name, include_private = false)
      component.respond_to?(name) || @view_context.respond_to?(name) || super
    end
  end

  define_method(:plain_erb) do |component|
    path = Rails.root.join("app/views/#{component.to_partial_path}.html.live.erb")
    source = ActionView::Template::Handlers::ERB::Erubi.new(File.read(path), escape: false, trim: true).src
    view_context = component.live_connection.view_context

    html, = view_context.with_render_context(component) do
      scope_class.new(component, view_context).run(source, component.send(:locals, view_context))
    end
    html
  end

  def fresh_render(component)
    state = component.all_reactive_variables.to_h do |name|
      value = component.public_send(name)
      [name, (value.is_a?(LiveCable::Delegator) ? value.to_a : value).deep_dup]
    end

    live_mount('template_parity', **state).rendered_html
  end

  def content(html)
    inner = Nokogiri::HTML5.fragment(html).element_children.first.inner_html
    inner.gsub(/(name="authenticity_token" value=)"[^"]*"/, '\1"token"').gsub(/\s+/, ' ').gsub(/>\s+</, '><').strip
  end

  def expect_parity(mounted, step)
    page = content(mounted.rendered_html)

    expect(page).to eq(content(fresh_render(mounted.component))), "#{step}: #{page}\nis not a fresh render"
    plain = content(plain_erb(mounted.component))
    expect(page).to eq(plain), "#{step}: #{page}\nis not plain ERB's #{plain}"
  end

  templates = {
    assign_if_expr: %i[bump toggle],
    attr_assign: %i[toggle bump],
    attr_control: %i[toggle bump toggle],
    block_local_vars: %i[bump rename],
    block_shadow: %i[bump rename add_item],
    brace_block: %i[bump add_item],
    case_in: %i[bump rename toggle],
    case_when: %i[bump bump],
    code_forms: %i[bump add_item rename],
    conditional_chain: %i[toggle bump rename toggle],
    content_for: %i[bump],
    cross_part_reassign: %i[bump toggle bump toggle],
    defined: %i[toggle bump],
    false_if: %i[toggle bump toggle],
    for_leak: %i[add_item bump clear_items add_item],
    for_method_then_local: %i[bump add_item clear_items],
    form_locals: %i[bump rename add_item],
    helper_blocks: %i[bump rename],
    hidden_read_later: %i[toggle add_item bump toggle clear_items],
    kernel_locals: %i[bump toggle rename],
    lambda_own_tag: %i[bump],
    lambda_param_shadow: %i[bump rename],
    local_assigns: %i[bump],
    loop_write_read: %i[add_item bump clear_items],
    masgn_splat: %i[bump add_item clear_items],
    method_named_locals: %i[bump rename],
    nested_blocks: %i[add_item bump],
    numbered_it: %i[bump add_item],
    opassign: %i[bump rename toggle],
    reactive_defined: %i[bump],
    reactive_opassign: %i[bump],
    reactive_orassign: %i[rename],
    reactive_self_assign: %i[add_item],
    regex_captures: %i[bump rename],
    render_partial_locals: %i[bump rename add_item],
    rescue_e: %i[bump toggle bump],
    rightward: %i[bump rename],
    shadow_reactive: %i[bump add_item],
    tag_combos: %i[bump toggle bump add_item],
    template_proc: %i[bump add_item],
    while_until: %i[bump bump],
  }

  templates.each do |tmpl, actions|
    it "matches in #{tmpl}" do
      mounted = live_mount('template_parity', tmpl: tmpl.to_s)
      expect_parity(mounted, 'mount')

      actions.each do |action|
        mounted.perform(action)
        expect_parity(mounted, action)
      end
    end
  end

  it 'covers every template' do
    files = Rails.root.glob('app/views/live/template_parity/*').map { |path| path.basename.to_s[/\w+/].to_sym }

    expect(files).to match_array(templates.keys)
  end
end
