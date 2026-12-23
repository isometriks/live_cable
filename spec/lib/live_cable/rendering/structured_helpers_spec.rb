# frozen_string_literal: true

require 'rails_helper'

# A tag helper with a block (tag.ul do, content_tag) whose body holds a
# control block compiles to the helper's own open and close tags, as values,
# around a body built as a tree, so loops inside it get keys and row ops.
# The helper still renders through Rails; these examples hold the HTML to
# what the same template renders with the helper kept as one HTML value.
RSpec.describe 'Structured tag helpers' do
  let(:component_class) do
    Class.new do
      def initialize(locals)
        @locals = locals
      end

      def live_connection = nil

      def method_missing(name, *args)
        @locals.key?(name) ? @locals[name] : super
      end

      def respond_to_missing?(name, include_private = false)
        @locals.key?(name) || super
      end
    end
  end

  def compile(source, structured: true)
    engine = LiveCable::Rendering::Renderer.new
    compiler = LiveCable::Rendering::Compiler.new(engine, structured:,
      helpers: LiveCable::Rendering::HelperIndex.parse(source))
    Herb.parse(source, track_whitespace: true).value.accept(compiler)
    compiler.generate_output
    [eval(engine.src), engine.send(:parts)] # rubocop:disable Security/Eval
  end

  def nodes(partial, **locals)
    component = component_class.new(locals)
    view_context = ApplicationController.new.view_context
    view_context.send(:context_stack).push(LiveCable::RenderContext.new(component))
    partial.for_component(component, view_context).render_changes(:all)
  end

  def render(source, structured: true, **locals)
    partial, = compile(source, structured:)
    nodes(partial, **locals).sum('') { |part| LiveCable::Rendering::Tree.render(part, partial.statics) }
  end

  # Herb trims whitespace around statement tags differently from Rails'
  # Erubi, so the reference is the same template with the helper kept as
  # one HTML value.
  def expect_same_output(source, **locals)
    expect(render(source, **locals)).to eq(render(source, structured: false, **locals))
  end

  # @return [Array<Array<String>>] The keys of every keyed loop in the node
  def loop_keys(node)
    return [] unless node.is_a?(Hash)

    own = node.key?('k') ? [node['k']] : []
    children = (node['d'] || node['r']&.flatten(1) || []).flat_map { |value| loop_keys(value) }
    own + children
  end

  def tree_part(source, **locals)
    partial, = compile(source)
    nodes(partial, **locals).find { |part| part.is_a?(Hash) }
  end

  list = <<~ERB
    <h1>Todos</h1>
    <%= tag.ul class: list_class, data: { kind: 'todo' } do %>
      <% items.each do |item| %>
        <li id="item-<%= item %>"><%= item %></li>
      <% end %>
    <% end %>
  ERB

  it 'renders what the helper renders, attributes and all' do
    expect_same_output(list, items: %w[a b], list_class: %w[x y])
    expect_same_output(list, items: %w[a b], list_class: nil)
    rails = ApplicationController.new.view_context.tag.ul(class: [nil, 'q'], data: { kind: 'todo' }) { '|' }

    expect(tree_part(list, items: %w[a], list_class: [nil, 'q'])['d'][0]).to eq(rails.split('|').first)
  end

  it 'keys the rows of a loop inside the helper' do
    part = tree_part(list, items: %w[a b], list_class: 'x')
    loop_node = part['d'][1]['d'].find { |value| value.is_a?(Hash) }

    expect(part['d'][0]).to eq('<ul class="x" data-kind="todo">')
    expect(part['d'][2]).to eq('</ul>')
    expect(loop_node['k']).to eq(%w[item-a item-b])
  end

  it 'sends row ops when an item is added' do
    partial, = compile(list)
    before = nodes(partial, items: %w[a b], list_class: 'x').find { |part| part.is_a?(Hash) }
    after = nodes(partial, items: %w[a c b], list_class: 'x').find { |part| part.is_a?(Hash) }
    diff = LiveCable::Rendering::Tree.diff(before, after)

    expect(diff.to_s).to include('"o"', 'item-c')
    expect(diff.to_s).not_to include('<ul')
  end

  it 'sends only the open tag when an attribute changes' do
    partial, = compile(list)
    before = nodes(partial, items: %w[a b], list_class: 'x').find { |part| part.is_a?(Hash) }
    after = nodes(partial, items: %w[a b], list_class: 'y').find { |part| part.is_a?(Hash) }

    expect(LiveCable::Rendering::Tree.diff(before, after).to_s).not_to include('item-a')
  end

  describe 'a body that renders blank, which capture replaces with the block value' do
    it 'renders an empty list as the helper does' do
      expect_same_output(list, items: [], list_class: 'x')
    end

    it 'writes the text the body ends with' do
      expect_same_output(<<~ERB, items: [])
        <p>x</p>
        <%= tag.ul do %><% items.each do |item| %><li><%= item %></li><% end %>
        <% end %>
      ERB
    end

    it "writes the body's last value" do
      source = "<p>x</p>\n<%= content_tag :div do %><% if flag %><b>on</b><% end %><%= tail %><% end %>\n"

      expect_same_output(source, flag: false, tail: '  ')
      expect_same_output(source, flag: false, tail: nil)
      expect(tree_part(source, flag: false, tail: '  ')).to be_a(Hash)
    end

    it 'writes the last value of the branch a body that ends with a conditional took' do
      source = "<p>x</p>\n<%= tag.div do %><% items.each do |i| %><b><%= i %></b><% end %>" \
               "<% if flag %>\n<% else %><%= tail %><% end %><% end %>\n"

      [[true, nil], [false, ' '], [false, nil]].each do |flag, tail|
        expect_same_output(source, items: [], flag:, tail:)
      end
      expect(tree_part(source, items: [], flag: true, tail: nil)).to be_a(Hash)
    end

    it "writes the last tag's value when that is a String, and stays a tree" do
      [%(<% if flag %><b>on</b><% end %><% seen = value %>),
        %(<% if flag %><b>on</b><% seen = value %><% else %><% seen = value %><% end %>)].each do |body|
        source = "<p>x</p>\n<%= tag.p do %>#{body}<% end %>\n"

        [[true, 'a<b'], [false, 'a<b'], [false, '<i>'.html_safe], [false, 3], [false, nil]].each do |flag, value|
          expect_same_output(source, flag:, value:)
        end
        expect(tree_part(source, flag: false, value: 1)).to be_a(Hash)
      end
    end

    it 'switches between the body and the blank one' do
      partial, = compile(list)
      [%w[a], [], %w[b c], []].each do |items|
        html = nodes(partial, items:, list_class: 'x').sum('') do |part|
          LiveCable::Rendering::Tree.render(part, partial.statics)
        end
        expect(html).to eq(render(list, structured: false, items:, list_class: 'x'))
      end
    end
  end

  it 'compiles content_tag the same way' do
    source = "<p>x</p>\n" \
             "<%= content_tag :ol, class: 'n' do %><% items.each do |i| %>" \
             "<li id=\"<%= i %>\"><%= i %></li><% end %><% end %>\n"

    expect_same_output(source, items: [1, 2])
    expect(tree_part(source, items: [1])['d'][0]).to eq('<ol class="n">')
  end

  it 'nests helpers' do
    source = <<~ERB
      <p>x</p>
      <%= tag.section class: 's' do %>
        <%= tag.ul do %>
          <% items.each do |i| %><li id="r<%= i %>"><%= i %></li><% end %>
        <% end %>
        <% if flag %><b>on</b><% end %>
      <% end %>
    ERB

    expect_same_output(source, items: [1, 2], flag: true)
    expect_same_output(source, items: [], flag: false)
    expect(loop_keys(tree_part(source, items: [1, 2], flag: true))).to eq([%w[r1 r2]])
  end

  it 'passes the builder to a body that takes it' do
    source = "<p>x</p>\n<%= tag.div do |t| %><% items.each do |i| %><%= t.span i %><% end %><% end %>\n"

    expect_same_output(source, items: [1, 2])
  end

  it "keeps content_for from inside the helper's body" do
    source = "<p>x</p>\n<%= tag.div do %><% content_for :side, 'aside' %><% if flag %>a<% end %><% end %>" \
             "<%= content_for(:side) %>\n"

    expect(render(source, flag: true)).to eq(render(source, structured: false, flag: true))
  end

  it 'keys a loop whose rows are tag helpers by the id they pass' do
    source = <<~ERB
      <p>x</p>
      <% items.each do |i| %>
        <%= tag.li id: "row-\#{i}" do %><% if i.odd? %><b><%= i %></b><% end %><% end %>
      <% end %>
    ERB

    expect_same_output(source, items: [1, 2])
    expect(tree_part(source, items: [1, 2])['k']).to eq(%w[row-1 row-2])
  end

  it 'keys rows a helper renders whole, such as link_to' do
    source = "<p>x</p>\n<% items.each do |i| %><%= link_to i, \"/t/\#{i}\", id: \"t-\#{i}\" %><% end %>\n"

    expect_same_output(source, items: [1, 2])
    expect(tree_part(source, items: [1, 2])['k']).to eq(%w[t-1 t-2])
  end

  it 'takes no key from a row that may not call its helper' do
    ['tag.li(i, id: i.succ) if i', 'i ? tag.li(i, id: i.succ) : "none"',
      'tag.li(i, id: i.succ) unless i.nil?'].each do |row|
      source = "<p>x</p>\n<% items.each do |i| %><%= #{row} %><% end %>\n"

      expect_same_output(source, items: [1, nil])
      expect(tree_part(source, items: [1, 2])).not_to have_key('k')
    end

    source = "<p>x</p>\n<% items.each do |i| %><%= tag.li id: i.succ do %><b><%= i %></b><% end if i %><% end %>\n"
    expect_same_output(source, items: [1, nil])
  end

  it 'leaves a helper whose block tag or end holds more than the call as one HTML value' do
    ['tag.p do %><% if flag %>y<% end %>z<% end if shown', 'shown && tag.p do %><% if flag %>y<% end %>z<% end',
      'tag.p do %><% if flag %>y<% end %>z<% end.to_s.upcase'].each do |helper|
      source = "<p>x</p>\n<%= #{helper} %>\n"

      [true, false].product([true, false]).each { |shown, flag| expect_same_output(source, shown:, flag:) }
    end
  end

  it 'still splits a helper whose end has a comment' do
    source = "<p>x</p>\n<%= tag.p do %><% if flag %>y<% end %><% end # tag.p %>\n"

    expect_same_output(source, flag: true)
    expect(tree_part(source, flag: true)).to be_a(Hash)
  end

  describe 'forms' do
    forms = {
      'form_with' => "form_with url: '/x', method: :patch, authenticity_token: false, class: css do |f|",
      'form_for' => "form_for :todo, url: '/x', authenticity_token: false, html: { class: css } do |f|",
      'form_tag' => "form_tag '/x', authenticity_token: false, class: css do",
    }

    forms.each do |name, call|
      it "keys a loop inside #{name}, around the tags Rails writes" do
        source = "<p>x</p>\n<%= #{call} %><% items.each do |i| %>" \
                 "<p id=\"line-<%= i %>\"><%= text_field_tag i %></p><% end %><% end %>\n"
        part = tree_part(source, items: %w[a b], css: 'c')

        expect_same_output(source, items: %w[a b], css: 'c')
        expect_same_output(source, items: [], css: 'c')
        expect(loop_keys(part)).to eq([%w[line-a line-b]])
        expect(part['d'][0]).to start_with('<form').and include('class="c"')
      end
    end

    it 'gives the body the builder, and the form what its fields need' do
      source = "<p>x</p>\n<%= form_with url: '/x', scope: :todo, authenticity_token: false do |f| %>" \
               "<% if flag %><%= f.file_field :image %><% end %><% end %>\n"

      expect_same_output(source, flag: true)
      expect(render(source, flag: true)).to include('multipart/form-data', 'name="todo[image]"')
      expect(render(source, flag: false)).not_to include('multipart/form-data')
    end

    it 'keeps fields_for, which may write its block many times, as one HTML value' do
      source = "<p>x</p>\n<%= form_with url: '/x', scope: :todo, authenticity_token: false do |f| %>" \
               "<%= f.fields_for :line do |l| %><% if flag %><%= l.text_field :a %><% end %><% end %><% end %>\n"

      expect_same_output(source, flag: true)
      expect(render(source, flag: true)).to include('name="todo[line][a]"')
    end

    it "leaves another object's method of the same name alone" do
      source = "<p>x</p>\n<%= maker.form_with do %><% if flag %>a<% end %><% end %>\n"
      maker = Class.new { def form_with = 'custom'.html_safe }.new

      expect(render(source, flag: true, maker:)).to include('custom')
    end
  end

  it 'leaves a helper with no control block in its body as it was' do
    source = "<p>x</p>\n<%= tag.div class: 'a' do %><b><%= name %></b><% end %>\n"
    _, parts = compile(source)

    expect(parts.map(&:first)).not_to include(:tree)
  end

  it 'drops what the body writes to the buffer itself, as a control block does' do
    source = "<p>x</p>\n<%= tag.div do %><% concat 'stray' %><% if flag %>a<% end %><% end %>\n"

    expect(render(source, flag: true)).to eq("<p>x</p>\n<div>a</div>")
    expect(render(source, structured: false, flag: true)).to eq("<p>x</p>\n<div>straya</div>")
  end
end
