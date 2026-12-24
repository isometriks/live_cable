# frozen_string_literal: true

require 'digest'
require 'prism'

module LiveCable
  module Rendering
    class Renderer < ::Herb::Engine
      # Each socket render gets a fresh view, so a part that reads content another part provides needs both to run
      VIEW_FLOW_CALLS = %i[content_for content_for? provide].freeze

      # What each part reads and writes, with the given names already locals
      # when the template starts, as a template's locals are in one ERB method.
      #
      # @param parts [Array<Array(Symbol, String)>]
      # @param locals [Array<Symbol>]
      # @yieldparam index [Integer]
      # @yieldparam parsed [Prism::ProgramNode]
      # @yieldparam accumulated_locals [Array<Symbol>] the locals in scope at the part
      # @return [Array<Hash, nil>]
      def self.part_metadata(parts, locals = [])
        accumulated_locals = locals

        metadata = parts.each_with_index.map do |(type, code), index|
          next nil if type == :static || code.nil? || code.empty?

          parsed = Prism.parse(code, scopes: [accumulated_locals]).value
          yield index, parsed, accumulated_locals if block_given?

          visitor = DependencyVisitor.new
          visitor.visit(parsed)

          local_reads = user_names(visitor.local_reads)
          local_writes = user_names(visitor.local_writes)
          local_check_code = +''

          local_writes.each do |local|
            local_check_code << "store_local(:#{local}, #{local}) if defined?(#{local})\n"
          end

          # A write that doesn't run, such as one in a false `if`, keeps the earlier value
          local_dependencies = (local_reads | local_writes) & accumulated_locals
          exposed_local_reads = visitor.exposed_local_reads & accumulated_locals

          # Track component.method_name calls separately for runtime expansion
          component_method_calls = user_names(visitor.component_method_calls.to_a)

          # Add locals defined in this part to accumulated list for next parts
          accumulated_locals |= local_writes

          {
            type:,
            code:,
            component_dependencies: user_names(visitor.variable_calls) - [:component],
            component_method_calls:,
            uses_view_flow: component_method_calls.intersect?(VIEW_FLOW_CALLS),
            passes_component: visitor.passes_component?,
            local_dependencies:,
            exposed_local_reads:,
            defines_locals: local_writes,
            local_check_code:,
          }
        end

        read_later = []
        metadata.reverse_each do |part|
          next unless part

          part[:feeds_later_parts] = part[:defines_locals].intersect?(read_later)
          read_later |= part[:exposed_local_reads]
        end
        metadata
      end

      # The names a tree part's bookkeeping uses (TreeBuilder) are not the
      # template's, so they never count as dependencies or locals.
      #
      # @param names [Array<Symbol>]
      # @return [Array<Symbol>]
      def self.user_names(names)
        names.reject { |name| name.start_with?('__lc_') }
      end

      # @param identifier [String, nil] The template's short identifier
      # @param virtual_path [String, nil]
      # @param live_partials [LiveCable::Rendering::LivePartials::Inliner, nil]
      #   The partials inlined into the template, checked for reads of its locals
      # @param marks [LiveCable::Rendering::LineMap::Marks, nil] The files the
      #   parts' line marks refer to
      # rubocop:disable Lint/MissingSuper
      def initialize(identifier = nil, virtual_path = nil, live_partials: nil, marks: nil)
        @identifier = identifier
        @virtual_path = virtual_path
        @live_partials = live_partials
        @marks = marks
        @newline_pending = 0
        @parts = []
        @statics = {}
        @streams = []
        @stream_metadata = {}
        @src = +''

        @bufvar = '@output_buffer'
        @src = String.new
        @chain_appends = nil
        @buffer_on_stack = false
        @debug = false
        @text_end = "'"
      end
      # rubocop:enable Lint/MissingSuper

      def src
        build_metadata
        args = [parts, identifier, virtual_path].map(&:inspect) << '@current_template' << statics.inspect
        args << (marks ? marks.files : []).inspect if marks || stream_metadata.any?
        args << stream_metadata.inspect if stream_metadata.any?
        partial = "::LiveCable::Rendering::Partial.new(#{args.join(', ')})"
        digest = Digest::SHA256.hexdigest(partial)

        "::LiveCable::Rendering::Partial.fetch(#{(identifier || digest).inspect}, #{digest.inspect}) { #{partial} }"
      end

      private

      # @return [String, nil]
      attr_reader :identifier

      # @return [String, nil]
      attr_reader :virtual_path

      # @return [LiveCable::Rendering::LivePartials::Inliner, nil]
      attr_reader :live_partials

      # @return [LiveCable::Rendering::LineMap::Marks, nil]
      attr_reader :marks

      # @return [Integer]
      attr_reader :newline_pending

      # @return [Array]
      attr_reader :parts

      # @return [Hash{Integer=>Array<String>}] The statics of every tree part's scopes
      attr_reader :statics

      # @return [Array<Hash>] Each stream the tree parts render, with the part it sits in
      attr_reader :streams

      # @return [Hash{Symbol=>Hash}] What Partial needs of each stream
      attr_reader :stream_metadata

      # @return [String]
      attr_reader :bufvar

      # @return [String]
      attr_reader :text_end

      # @return [void]
      def build_metadata
        self.class.part_metadata(parts) do |index, parsed, accumulated_locals|
          parsed.accept(LivePartials::ScopeCheck.new(live_partials.files, identifier)) if live_partials&.files&.any?
          add_stream_metadata(index, parsed, accumulated_locals)
        end
      end

      # A row's reads never re-render the part it sits in: its code is a
      # method of its own, not part of the part's code.
      #
      # @param index [Integer] The part's index among all parts
      # @param parsed [Prism::ProgramNode] The part's code
      # @param accumulated_locals [Array<Symbol>] The locals earlier parts define
      # @return [void]
      def add_stream_metadata(index, parsed, accumulated_locals)
        streams.each do |stream|
          next unless stream[:index] == index

          row = Prism.parse(stream[:code], scopes: [[stream[:param], Streams::KEY.to_sym]]).value
          row.accept(LivePartials::ScopeCheck.new(live_partials.files, identifier)) if live_partials&.files&.any?
          Streams::RowCheck.check!(stream, accumulated_locals | Streams::CallSiteLocals.at(parsed, stream[:scope]))

          visitor = DependencyVisitor.new
          visitor.visit(row)

          stream_metadata[stream[:name]] = stream.slice(:part, :path, :scope, :param, :code, :user_id_code, :key_id,
            :virtual_path).merge(component_method_calls: self.class.user_names(visitor.component_method_calls.to_a))
        end
      end

      # Adds a tree part's code, which returns its node, and its statics.
      # Newlines Herb held back from the previous text part would otherwise
      # land in the node's code, where nothing writes them, so they become a
      # text part of their own first.
      #
      # A stream's part is its position among the parts render_changes
      # returns, which leaves out :code parts.
      #
      # @param code [String] Ruby that returns the node
      # @param tree_statics [Hash{Integer=>Array<String>}]
      # @param tree_streams [Hash{Symbol=>Hash}] The streams in the tree (see TreeBuilder#build)
      # @return [void]
      def add_tree(code, tree_statics, tree_streams = {})
        if newline_pending.positive?
          flush_newline_if_pending(pending_src)
          finish_method(:text)
        end

        part = parts.count { |type, _| type != :code }
        tree_streams.each { |name, stream| streams << stream.merge(name:, index: parts.length, part:) }

        pending_src << code
        statics.merge!(tree_statics)
      end

      # Ruby that writes to @output_buffer the way a plain part does, for a
      # construct inside a tree part that is captured to HTML.
      #
      # @yieldparam engine [LiveCable::Rendering::Renderer] A renderer to emit the construct into
      # @return [String]
      def buffer_code_for
        engine = self.class.new
        yield engine
        engine.send(:flush_newline_if_pending, engine.send(:pending_src))
        engine.send(:pending_src)
      end

      # The reader for @src, which #src can't be: it returns the compiled template
      #
      # @return [String] The code of the part being built
      def pending_src
        @src
      end

      def finish_method(type)
        # Skip empty parts (e.g. whitespace-only text absorbed by newline_pending).
        # Pending newlines will be flushed into the next part automatically.
        return if @src.empty?

        parts << [type, @src]
        @src = +''
      end

      def add_text(text)
        return if text.empty?

        if text == "\n"
          @newline_pending += 1
        else
          with_buffer do
            @src << ".safe_append='"
            @src << ("\n" * newline_pending) if newline_pending.positive?
            @src << text.gsub(/['\\]/, '\\\\\&') << text_end
          end

          @newline_pending = 0
        end
      end

      def add_expression(indicator, code)
        add_rails_expression(indicator, code, wrap_parentheses: true)
      end

      def add_expression_block(indicator, code)
        add_rails_expression(indicator, code, wrap_parentheses: false)
      end

      def add_rails_expression(indicator, code, wrap_parentheses:)
        flush_newline_if_pending(@src)

        with_buffer do
          @src << if (indicator == '==') || @escape
                    '.safe_expr_append='
                  else
                    '.append='
                  end

          if wrap_parentheses
            @src << '(' << code << trailing_newline(code) << ')'
          else
            @src << ' ' << code << trailing_newline(code)
          end
        end
      end

      def add_code(code)
        flush_newline_if_pending(@src)
        super
      end

      def add_postamble(_)
        flush_newline_if_pending(@src)
        super
      end

      def flush_newline_if_pending(src)
        return unless newline_pending.positive?

        with_buffer { src << ".safe_append='#{"\n" * newline_pending}" << text_end }
        @newline_pending = 0
      end
    end
  end
end
