# frozen_string_literal: true

require_relative 'partial_renderer'

module LiveCable
  module Rendering
    class Partial
      CACHE = Concurrent::Map.new

      # @return [Partial]
      def self.fetch(key, digest)
        cached_digest, partial = CACHE[key]
        return partial if cached_digest == digest

        partial = yield
        CACHE[key] = [digest, partial]
        partial
      end

      # @return [Hash{Integer=>Array<String>}] The statics of the template's tree parts
      attr_reader :statics

      # @param parts [Array<Array(Symbol, String)>] Each part's type and code
      # @param metadata [Array<Hash, nil>] Each part's dependencies
      # @param identifier [String, nil] The template's file
      # @param virtual_path [String, nil]
      # @param template [ActionView::Template, nil]
      # @param statics [Hash{Integer=>Array<String>}] The statics of the template's tree parts
      # @param files [Array<String>] The template's file, then each live partial
      #   inlined into it, as the parts' line marks number them (see LineMap)
      def initialize(parts, metadata, identifier, virtual_path = nil, template = nil, statics = {}, files = [])
        @parts = parts
        @metadata = metadata
        @identifier = identifier
        @virtual_path = virtual_path
        @template = template
        @statics = statics.transform_values { |strings| strings.map(&:freeze).freeze }.freeze
        @files = files
        @renderer_class = build_renderer_class
      end

      # @return [PartialRenderer]
      def for_component(component, view_context)
        renderer_class.new(component, parts, view_context, virtual_path, template)
      end

      # Points the error's frames in this template's part methods at the
      # template and partial lines they ran.
      #
      # @param error [Exception]
      # @return [void]
      def rewrite_backtrace(error)
        line_map.rewrite(error)
      end

      # ActionView calls this when a template is rendered as a partial or a plain
      # template; only Component#render_in can render a Partial.
      def to_s
        raise LiveCable::Error,
          "#{identifier} is a component template and can only be rendered by its component. " \
          'Render the component with live(...) or render(component), or make the partial a .html.erb template.'
      end

      private

      # @return [Array]
      attr_reader :parts

      # @return [Array]
      attr_reader :metadata

      # @return [String]
      attr_reader :identifier

      # @return [String, nil]
      attr_reader :virtual_path

      # @return [ActionView::Template, nil]
      attr_reader :template

      # @return [Class<PartialRenderer>]
      attr_reader :renderer_class

      # @return [Array<String>]
      attr_reader :files

      # @return [String] The file the part methods are compiled under
      def path
        files.first || __FILE__
      end

      # @return [LineMap]
      def line_map
        @line_map ||= LineMap.new(parts, files, path)
      end

      # @return [Class<PartialRenderer>]
      def build_renderer_class
        partial = self
        metadata = self.metadata
        path = self.path
        syntax_message = ->(error, index) { line_map.syntax_message(error, index) }

        Class.new(PartialRenderer) do
          @metadata = metadata
          @partial = partial

          class << self
            # @return [Array<Hash, nil>]
            attr_reader :metadata

            # @return [LiveCable::Rendering::Partial]
            attr_reader :partial
          end

          metadata.each_with_index do |part_metadata, index|
            next unless part_metadata

            type = part_metadata[:type]
            code = part_metadata[:code]
            component_dependencies = part_metadata[:component_dependencies]
            component_method_calls = part_metadata[:component_method_calls] || []
            local_dependencies = part_metadata[:local_dependencies]
            exposed_local_reads = part_metadata[:exposed_local_reads]
            defines_locals = part_metadata[:defines_locals]
            local_check_code = part_metadata[:local_check_code]

            # Runs whatever changed: it feeds a later part, or reads what static analysis can't follow
            always_runs = part_metadata.values_at(:feeds_later_parts, :uses_view_flow, :passes_component).any?
            skip_check = if type == :code || always_runs
                           ''
                         else
                           <<~SKIP_CHECK
                             return nil if should_skip_part?(
                               __live_changes,
                               #{component_dependencies.inspect},
                               #{component_method_calls.inspect},
                               #{exposed_local_reads.inspect}
                             )
                           SKIP_CHECK
                         end

            # Earlier parts' locals become Ruby locals in this part's method, as
            # they would be in one ERB method body.
            local_init_code = local_dependencies.map { |dep| "#{dep} = @locals[:#{dep}]" }.join("\n")

            # A tree part's code returns its node rather than writing to the
            # buffer (see TreeBuilder).
            capture = type == :tree ? 'render_tree' : 'with_buffer'

            # Part code runs inside this method, so its parameter must not shadow a name the template uses.
            preamble = <<~RUBY
              def render_part_#{index}(__live_changes)
                #{skip_check}
                mark_locals_dirty(#{defines_locals.inspect})

                #{capture} do
                  begin
                    #{local_init_code}
            RUBY

            # The part's code starts on line 1, where LineMap numbers it
            begin
              class_eval(<<~RUBY, path, 1 - preamble.count("\n")) # rubocop:disable Style/EvalWithLocation
                #{preamble}#{code}
                    ensure
                      #{local_check_code}
                    end
                  end
                end
              RUBY
            rescue SyntaxError => e
              raise SyntaxError, syntax_message.call(e, index)
            end
          end
        end
      end
    end
  end
end
