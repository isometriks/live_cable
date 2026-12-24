# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Warnings about unkeyed loops' do
  let(:config) { LiveCable.configuration }
  # warn_once remembers a message for the whole run, so each example compiles a template of its own
  let(:name) { "host_#{SecureRandom.hex(4)}" }
  let(:host) { "app/views/live/unkeyed/#{name}.html.live.erb" }
  let(:warnings) { [] }

  let(:component_class) do
    Class.new do
      def initialize(names) = @names = names

      def live_connection = nil

      def method_missing(name, *args)
        @names.key?(name) ? @names[name] : super
      end

      def respond_to_missing?(name, include_private = false)
        @names.key?(name) || super
      end
    end
  end

  around do |example|
    original = config.warn_unkeyed_loops
    config.warn_unkeyed_loops = true
    example.run
  ensure
    config.warn_unkeyed_loops = original
  end

  before do
    allow(LiveCable.logger).to receive(:warn).and_wrap_original do |original, message|
      message.start_with?('[LiveCable]') && message.include?('loop') ? warnings << message : original.call(message)
    end
  end

  def compile(source)
    virtual_path = "live/unkeyed/#{name}"
    identifier = Rails.root.join("app/views/#{virtual_path}.html.live.erb").to_s
    template = ActionView::Template.new(source, identifier, LiveCable::Rendering::Handler,
      locals: [], format: :html, virtual_path:)
    LiveCable::Rendering::Handler.call(template, source)
  end

  def render(source, **names)
    LiveCable::Rendering::Partial::CACHE.clear
    partial = eval(compile(source)) # rubocop:disable Security/Eval
    component = component_class.new(names)
    view_context = ApplicationController.new.view_context
    view_context.send(:context_stack).push(LiveCable::RenderContext.new(component))
    partial.for_component(component, view_context).render_changes(:all)
  end

  def fix(variable)
    "id=\"<%= dom_id(#{variable}) %>\" or live-key=\"<%= #{variable}.id %>\""
  end

  def wrapped(loop)
    "<div>\n  <ul>\n#{loop.gsub(/^/, '    ')}  </ul>\n</div>\n"
  end

  fields_loop = <<~ERB
    <% items.each do |item| %>
      <li><%= item %> <input name="note" value="<%= item %>"></li>
    <% end %>
  ERB

  plain_loop = <<~ERB
    <% items.each do |item| %>
      <li><%= item %></li>
    <% end %>
  ERB

  describe 'a loop whose rows render form fields' do
    it 'warns once, naming the loop and the fix' do
      source = wrapped(fields_loop)

      2.times { render(source, items: %w[a b]) }

      expect(warnings.length).to eq(1)
      expect(warnings.first).to start_with("[LiveCable] #{host}:3: this loop's rows render form fields but have no key")
      expect(warnings.first).to include(fix('item'))
    end

    it 'warns for fields a form helper renders, in a nested element' do
      compile(wrapped(<<~ERB))
        <% items.each do |todo| %>
          <li><label><%= check_box_tag 'done[]', todo %> <%= todo %></label></li>
        <% end %>
      ERB

      expect(warnings.length).to eq(1)
      expect(warnings.first).to include("#{host}:3:", fix('todo'))
    end

    it 'warns for a loop inside a tag helper, whose body compiles to a tree' do
      compile(<<~ERB)
        <div>
          <%= tag.ul class: 'items' do %>
            <% items.each do |item| %>
              <li><input name="note" value="<%= item %>"></li>
            <% end %>
          <% end %>
        </div>
      ERB

      expect(warnings.length).to eq(1)
      expect(warnings.first).to include("#{host}:3:", fix('item'))
    end

    it 'warns for a loop inside form_with, whose body compiles to a tree' do
      compile(<<~ERB)
        <div>
          <%= form_with url: '/x' do |f| %>
            <% items.each do |item| %>
              <li><input name="note" value="<%= item %>"></li>
            <% end %>
          <% end %>
        </div>
      ERB

      expect(warnings).to contain_exactly(a_string_including("#{host}:3:", fix('item')))
    end

    it 'does not warn for a loop inside another block helper, which stays HTML' do
      compile(<<~ERB)
        <div>
          <%= f.fields_for :lines do |l| %>
            <% items.each do |item| %>
              <li><input name="note" value="<%= item %>"></li>
            <% end %>
          <% end %>
        </div>
      ERB

      expect(warnings).to be_empty
    end

    it 'warns for a select and a textarea' do
      compile(wrapped(<<~ERB))
        <% items.each do |item| %>
          <li><select name="a"><option><%= item %></option></select></li>
        <% end %>
        <% items.each_with_index do |item, index| %>
          <li><textarea name="b"><%= item %></textarea></li>
        <% end %>
      ERB

      expect(warnings).to contain_exactly(a_string_including("#{host}:3:"), a_string_including("#{host}:6:"))
    end

    it 'warns for a select whose open tag is a conditional' do
      compile(wrapped(<<~ERB))
        <% items.each do |item| %>
          <li><% if item %><select class="a"><% else %><select class="b"><% end %><option>1</option></select></li>
        <% end %>
      ERB

      expect(warnings).to contain_exactly(a_string_including("#{host}:3:"))
    end

    it "warns for a form builder's own field method" do
      compile(wrapped("<% items.each do |item| %><li><%= form.money_field :price %></li><% end %>\n"))

      expect(warnings.length).to eq(1)
    end

    it "doesn't take Enumerable#select or a helper of the app's for a field" do
      compile(wrapped(<<~ERB))
        <% items.each do |item| %><li><%= item.select { it }.join + sort_field(item) %></li><% end %>
      ERB

      expect(warnings).to be_empty
    end

    it "doesn't warn for rows that are always the same" do
      ['3.times', '1.upto(3)', 'SIZES.each', 'Shop::SIZES.each_with_index'].each do |rows|
        compile(wrapped("<% #{rows} do |item| %><li><input name=\"size\"></li><% end %>\n"))
      end

      expect(warnings).to be_empty
    end

    it 'warns for the records a model finds' do
      compile(wrapped("<% Message.find_each do |item| %><li><input name=\"size\"></li><% end %>\n"))

      expect(warnings.length).to eq(1)
    end

    it "doesn't warn when the page can match the rows by an id the compiler can't key by" do
      compile(wrapped("<% items.each do |item| %><li id=\"<%= row_id(item) %>\"><input name=\"a\"></li><% end %>\n"))

      expect(warnings).to be_empty
    end

    it 'names a live partial and the line of its loop' do
      compile("<div>\n  <%= render 'live/unkeyed/notes', items: %>\n</div>\n")

      expect(warnings.length).to eq(1)
      expect(warnings.first).to start_with(
        '[LiveCable] app/views/live/unkeyed/_notes.html.live.erb:3: this loop\'s rows render form fields'
      )
    end

    it "sees the fields of a live partial the loop's rows render" do
      compile(wrapped(<<~ERB))
        <% items.each do |item| %>
          <%= render 'live/unkeyed/note_row', item: %>
        <% end %>
      ERB

      expect(warnings.length).to eq(1)
      expect(warnings.first).to include("#{host}:3:", fix('item'))
    end

    it 'warns for a collection render of a partial with fields' do
      compile(wrapped("<%= render partial: 'live/unkeyed/note_row', collection: items, as: :item %>\n"))

      expect(warnings.length).to eq(1)
      expect(warnings.first).to include("#{host}:3:", fix('item'))
    end
  end

  describe 'a loop that renders many rows' do
    it 'warns when one render has more rows than the limit, once' do
      source = wrapped(plain_loop)

      render(source, items: (1..50).to_a)
      expect(warnings).to be_empty

      2.times { render(source, items: (1..51).to_a) }
      expect(warnings.length).to eq(1)
      expect(warnings.first).to start_with(
        "[LiveCable] #{host}:3: this loop rendered more than 50 rows without a key"
      )
      expect(warnings.first).to include(fix('item'))
    end
  end

  describe 'loops it leaves alone' do
    it 'does not warn for a keyed loop' do
      render(wrapped(<<~ERB), items: (1..100).to_a)
        <% items.each do |item| %>
          <li id="item-<%= item %>"><input name="note" value="<%= item %>"></li>
        <% end %>
        <% items.each do |item| %>
          <li live-key="<%= item %>"><input name="note"></li>
        <% end %>
        <% items.each do |item| %>
          <%# a row %>
          <li id="row-<%= item %>"><input name="note"></li>
        <% end %>
      ERB

      expect(warnings).to be_empty
    end

    it 'does not warn for a loop over a literal, whose rows never shift' do
      render(wrapped(<<~ERB), items: [])
        <% %w[s m].each do |size| %>
          <label><input type="radio" name="size" value="<%= size %>"> <%= size %></label>
        <% end %>
        <% (1..60).each do |n| %>
          <li><%= n %></li>
        <% end %>
      ERB

      expect(warnings).to be_empty
    end

    it 'does not count fields that hold nothing the user sets' do
      compile(wrapped(<<~ERB))
        <% items.each do |item| %>
          <li><input type="hidden" name="a"><input type="submit"><%= hidden_field_tag :b, item %></li>
        <% end %>
      ERB

      expect(warnings).to be_empty
    end

    it 'does not warn for a loop whose body is only a live(...) call' do
      code = compile(wrapped(<<~ERB))
        <% items.each do |item| %>
          <%= live('todo_card', id: item[:id], todo: item) %>
        <% end %>
        <% items.each do |item| %>
          <%= live('todo_card', id: next_id, todo: item) %>
        <% end %>
      ERB

      expect(warnings).to be_empty
      expect(code).not_to include('UnkeyedLoop')
    end

    it "does not warn for a collection stream's rows" do
      code = compile(<<~ERB)
        <div>
          <ul live-stream="messages">
            <%= live_stream_for :messages do |message| %>
              <li><input name="body" value="<%= message.body %>"></li>
            <% end %>
          </ul>
        </div>
      ERB

      expect(warnings).to be_empty
      expect(code).not_to include('UnkeyedLoop')
    end

    it 'does not check a loop when the warning is off' do
      config.warn_unkeyed_loops = false

      code = compile(wrapped(fields_loop + plain_loop))
      render(wrapped(fields_loop + plain_loop), items: (1..100).to_a)

      expect(warnings).to be_empty
      expect(code).not_to include('UnkeyedLoop')
    end
  end

  describe 'the default' do
    it 'is on in development only' do
      %w[development test production].each do |env|
        allow(Rails).to receive(:env).and_return(ActiveSupport::StringInquirer.new(env))

        expect(LiveCable::Configuration.new.warn_unkeyed_loops).to be(env == 'development')
      end
    end
  end
end
