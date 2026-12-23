# frozen_string_literal: true

module LiveCable
  module Rendering
    class Handler < ActionView::Template::Handlers::ERB
      # @param template [ActionView::Template]
      # @param source [String]
      # @return [String] The template's Ruby
      def call(template, source)
        return LivePartials.refusal(template) if LivePartials.partial?(template)

        parse_result = ::Herb.parse(source, track_whitespace: true)
        ast = parse_result.value

        live_partials = LivePartials::Inliner.for(template)
        marks = LineMap::Marks.new(template.identifier)
        engine = Renderer.new(template.short_identifier, template.virtual_path, live_partials:, marks:)
        compiler = Compiler.new(engine, live_partials:, marks:, helpers: HelperIndex.parse(source))
        ast.accept(compiler)

        compiler.generate_output
        engine.src
      end
    end
  end
end
