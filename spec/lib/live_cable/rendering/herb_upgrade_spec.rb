# frozen_string_literal: true

require 'rails_helper'

# What changed, or had to be held in place, when Herb went from 0.10 to 0.11.
RSpec.describe 'Compiling with Herb 0.11' do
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

  def compile(source, structured: true, marks: nil)
    engine = LiveCable::Rendering::Renderer.new(marks:)
    compiler = LiveCable::Rendering::Compiler.new(engine, structured:, marks:)
    Herb.parse(source, track_whitespace: true).value.accept(compiler)
    compiler.generate_output
    engine
  end

  def render(source, structured: true, **locals)
    partial = eval(compile(source, structured:).src) # rubocop:disable Security/Eval
    component = component_class.new(locals)
    view_context = ApplicationController.new.view_context
    view_context.send(:context_stack).push(LiveCable::RenderContext.new(component))
    parts = partial.for_component(component, view_context).render_changes(:all)
    parts.sum('') { |part| LiveCable::Rendering::Tree.render(part, partial.statics) }
  end

  it "adds no part for the newlines Herb would pad a multi-line tag's code with" do
    parts = compile("<%\n  a = 1\n  b = 2\n%>\n<p><%= a + b %></p>\n<%# one\n  two %>\n<p>x</p>\n").send(:parts)

    expect(parts.map(&:first)).to eq(%i[code text expr text])
  end

  it "keeps the line mark of a statement followed by markup on its line, which Herb's trim rewrites" do
    marks = LiveCable::Rendering::LineMap::Marks.new('t.live.erb')
    source = "<div>\n  <% if true %><% c = 1 %><em><%= c %></em><% end %>\n</div>\n"
    code = compile(source, marks:).send(:parts).map(&:last).join

    expect(code).to match(/if true \n#__lc_line 0 2 1 1\n/)
    expect(code).to match(/c = 1 \n#__lc_line 0 2 1 1\n/)
  end

  it 'keeps the indentation between the attributes of a multi-line open tag, as Rails does' do
    source = "<button\n    class=\"a\"\n    id=\"b\">go</button>\n"

    expect(render(source)).to eq(source)
    expect(render(source)).to eq(ApplicationController.render(inline: source))
  end

  it 'writes an escaped <%% tag as literal ERB, as Rails does' do
    source = "<p><%%= literal %></p>\n"

    expect(render(source)).to eq("<p><%= literal %></p>\n")
    expect(render(source, structured: false)).to eq(ApplicationController.render(inline: source))
  end

  it 'reads a strict-locals comment as a comment, not as the content of a stream row' do
    expect(Herb.parse("<%# locals: (a:) -%>\n<p></p>").value.children.first).to be_a(Herb::AST::ERBCommentNode)
  end
end
