# frozen_string_literal: true

require 'prism'

module LiveCable
  module Rendering
    # Splits a .live.erb template into parts: one per top-level text, Ruby tag
    # or control block. A control block that branches or loops compiles to a
    # node (see Tree and TreeBuilder), so a change inside it sends only the
    # values that changed; any other block renders to one HTML string.
    #
    # The structure is recorded by tagging tokens rather than by emitting new
    # ones, so the whitespace Herb produces is the same either way.
    class Compiler < ::Herb::Engine::Compiler
      Structure = TreeBuilder::Structure

      # Block helpers whose body runs once per element, so the body can be
      # split into a row of values like a for or while loop. Any other block
      # (content_for, cache, capture, a form builder...) may capture or discard
      # what its body writes, so it is rendered to HTML as one value instead.
      ITERATION_METHODS = %i[
        each each_with_index each_with_object each_slice each_cons each_pair each_key each_value each_entry
        reverse_each find_each times upto downto step
      ].to_set.freeze

      # What a row key's Ruby may consist of, so that reading it before the row
      # renders cannot change what the row renders: the loop's own variables,
      # literals, and calls made on them (todo.id, todo[:id], dom_id(todo)).
      KEY_NODES = [
        Prism::ProgramNode, Prism::StatementsNode, Prism::ArgumentsNode, Prism::ParenthesesNode,
        Prism::StringNode, Prism::InterpolatedStringNode, Prism::EmbeddedStatementsNode, Prism::SymbolNode,
        Prism::IntegerNode, Prism::LocalVariableReadNode, Prism::CallNode
      ].freeze
      RECEIVERLESS_KEY_CALLS = %i[dom_id].freeze

      KEY_ATTRIBUTES = %w[live-key id].freeze
      # The tokens that can open a structured block: a structured helper's is its block tag's
      OPENING_TYPES = %i[code expr_block expr_block_escaped].freeze
      OPAQUE_MARKERS = %i[opaque_open opaque_close].freeze

      # A block around the point being compiled that a stream can't sit in:
      # a loop, a stream's row, or a construct rendered to one HTML string.
      # A loop without row keys carries its UnkeyedLoop while warnings are on.
      Enclosing = Struct.new(:kind, :label, :location, :unkeyed)

      LITERAL_COLLECTIONS = [Prism::ArrayNode, Prism::HashNode, Prism::RangeNode, Prism::AssocNode].freeze
      LITERAL_NODES = [
        Prism::StringNode, Prism::SymbolNode, Prism::IntegerNode, Prism::FloatNode, Prism::TrueNode, Prism::FalseNode,
        Prism::NilNode
      ].freeze

      # An input of these types holds nothing the user set
      STATELESS_INPUT_TYPES = %w[hidden submit button reset image].freeze

      # Where the browser's parser would move rows out of their container
      STREAM_CONTAINER_TAGS = {
        'table' => 'the browser moves rows out of a <table>: put the call in its <tbody>',
        'p' => 'a <p> can only hold inline content: use a <div>',
      }.freeze
      FOREIGN_TAGS = %w[svg math].freeze

      # Helpers that write their block once, in place, between an open and a
      # close tag they build, so their body can compile to a tree
      STRUCTURED_HELPERS = %w[
        ActionView::Helpers::TagHelper#tag ActionView::Helpers::TagHelper#content_tag
      ].freeze

      # The same, among Rails' form helpers, which Herb has no element for.
      # fields_for isn't one: it writes its block once per record.
      FORM_HELPERS = %i[form_with form_for form_tag].freeze

      # Helpers whose id: or live-key: Herb reads as the id of the one element they write
      KEYED_HELPERS = (STRUCTURED_HELPERS + %w[ActionView::Helpers::UrlHelper#link_to]).freeze

      # The control nodes worth splitting a helper's body for
      STRUCTURAL_NODES = [
        Herb::AST::ERBIfNode, Herb::AST::ERBUnlessNode, Herb::AST::ERBCaseNode, Herb::AST::ERBCaseMatchNode,
        Herb::AST::ERBForNode, Herb::AST::ERBWhileNode, Herb::AST::ERBUntilNode, Herb::AST::ERBBlockNode
      ].freeze

      # @param engine [LiveCable::Rendering::Renderer]
      # @param options [Hash] Herb's compiler options
      # @param structured [Boolean] Whether top-level control blocks compile
      #   to nodes rather than HTML strings; specs turn it off to check both render the same HTML
      # @param live_partials [LivePartials::Inliner, nil] Inlines the live
      #   partials this file renders; nil compiles renders as plain calls
      # @param marks [LineMap::Marks, nil] Records where each tag's Ruby came
      #   from; nil leaves the code unmarked
      # @param file [String, nil] The identifier of the file being compiled
      # @param helpers [HelperIndex, nil] The helper elements in the file; nil
      #   compiles every block helper to one HTML value
      def initialize(engine, options = {}, structured: true, live_partials: nil, marks: nil, file: marks&.files&.first,
                     helpers: nil)
        super(engine, options)

        @helpers = helpers
        @structured = structured
        @live_partials = live_partials
        @marks = marks
        @file = file
        @enclosing = []
        @stream_sites = {}
        @stream_containers = {}.compare_by_identity
        @unnamed_containers = {}.compare_by_identity
        @row_root = nil
        @unsupported = nil
        @next_tag = nil
        @scope_count = 0
        @in_subsequent = false
        @output_seen = false
        @built_tree = nil
      end

      # @param node [Herb::AST::ERBContentNode]
      # @return [void]
      def visit_erb_content_node(node)
        start = tokens.length
        site = live_partials&.site_for(node)
        site ? inline_partial(node, site) : super
        locate(node, start)
        note_field if !site && output_tag?(node) && UnkeyedLoop.field_helper?(node.content.value)
      end

      # Sentinel tokens carry a "\n" value so herb's whitespace helpers
      # (at_line_start?, preceding_token_ends_with_newline?) treat them like
      # a line boundary instead of crashing on a nil value.
      #
      # @param node [Herb::AST::Node] An ERB control node
      # @yield Visits the node's body, inside its tags
      # @return [void]
      def visit_erb_control_node(node, &block)
        live_partials&.check!(node) if node.content
        tag = next_tag
        self.next_tag = nil

        @tokens << [:block_start, "\n"]
        start = tokens.length
        super do
          locate(node, start)
          tag_code_token(tag) if tag && node.content
          block&.call
        end
        @tokens << [:block_end, "\n"]
      end

      # @param node [Herb::AST::ERBBlockNode]
      # @return [void]
      def visit_erb_block_node(node)
        live_partials&.check!(node)
        start = tokens.length

        if (call = Streams::Call.parse(node, location(node)))
          visit_stream(node, call)
        elsif !structuring?
          wrap_block { super }
        elsif iteration?(node)
          wrap_block do
            visit_loop(node) { visit_all(node.body) }
          end
        elsif structured_helper?(node)
          visit_structured_helper(node)
        else
          wrap_block(:opaque) do
            enclosed(:helper, construct_label(node), node) { super }
          end
        end

        locate(node, start, node.end_node)
      end

      # @param node [Herb::AST::HTMLElementNode]
      # @return [void]
      def visit_html_element_node(node)
        check_stream_container(node)
        note_field if field_element?(node)
        super
      end

      # A stream row's root element gets the row's key as its id, and a stream's
      # container its live-stream, each first
      #
      # @param node [Herb::AST::HTMLOpenTagNode]
      # @return [void]
      def visit_html_open_tag_node(node)
        stream = unnamed_containers.delete(node)
        return super unless stream || row_root.equal?(node)

        add_text(node.tag_opening&.value || '<')
        add_text(node.tag_name.value)
        if stream
          add_text(" live-stream=\"#{stream}\"")
        else
          self.row_root = nil
          add_text(' id="')
          add_expression_with_escaping(Streams::KEY, should_escape_output?('<%='))
          add_text('"')
        end
        visit_all(node.children)
        add_text(node.tag_closing&.value || '>')
      end

      # @param node [Herb::AST::ERBIfNode]
      # @return [void]
      def visit_erb_if_node(node)
        return super unless structuring?

        if in_subsequent
          self.in_subsequent = false
          branch(node) do
            visit_all(node.statements)
            visit_subsequent(node.subsequent)
          end
        else
          conditional(node) do
            visit_all(node.statements)
            visit_subsequent(node.subsequent)
          end
        end
      end

      # @param node [Herb::AST::ERBElseNode]
      # @return [void]
      def visit_erb_else_node(node)
        return super unless structuring?

        branch(node) { visit_all(node.statements) }
      end

      # @param node [Herb::AST::ERBUnlessNode]
      # @return [void]
      def visit_erb_unless_node(node)
        return super unless structuring?

        conditional(node) do
          visit_all(node.statements)
          visit(node.else_clause)
        end
      end

      # @param node [Herb::AST::ERBCaseNode]
      # @return [void]
      def visit_erb_case_node(node)
        return super unless structuring?

        case_conditional(node)
      end

      # @param node [Herb::AST::ERBCaseMatchNode]
      # @return [void]
      def visit_erb_case_match_node(node)
        return super unless structuring?

        case_conditional(node)
      end

      # @param node [Herb::AST::ERBWhenNode]
      # @return [void]
      def visit_erb_when_node(node)
        return super unless structuring?

        branch(node) { visit_all(node.statements) }
      end

      # @param node [Herb::AST::ERBInNode]
      # @return [void]
      def visit_erb_in_node(node)
        return super unless structuring?

        branch(node) { visit_all(node.statements) }
      end

      # @param node [Herb::AST::ERBForNode]
      # @return [void]
      def visit_erb_for_node(node)
        return super unless structuring?

        visit_loop(node) { visit_all(node.statements) }
      end

      # @param node [Herb::AST::ERBWhileNode]
      # @return [void]
      def visit_erb_while_node(node)
        return super unless structuring?

        visit_loop(node) { visit_all(node.statements) }
      end

      # @param node [Herb::AST::ERBUntilNode]
      # @return [void]
      def visit_erb_until_node(node)
        return super unless structuring?

        visit_loop(node) { visit_all(node.statements) }
      end

      # @param node [Herb::AST::ERBBeginNode]
      # @return [void]
      def visit_erb_begin_node(node)
        return super unless structuring?

        start = tokens.length
        enclosed(:begin, 'begin', node) { super }
        mark_opaque(start)
      end

      def generate_output
        optimized = optimize_tokens(marks ? tokens.map { |token| marks.mark(token) } : tokens)

        optimized.map do |type, value, context|
          if type == :block
            generate_block(value)
            self.output_seen = true
          else
            generate_for_token(type, value, context)
            self.output_seen ||= type != :code && (type != :text || value.match?(/\S/))
            engine.send(:finish_method, type)
          end
        end
      end

      # @param type [Symbol] The token's type
      # @param value [String] The token's text or code
      # @param _context [Symbol, LiveCable::Rendering::TreeBuilder::Structure, nil]
      # @param _escaped [Boolean, nil]
      # @param target [LiveCable::Rendering::Renderer] The engine to emit into
      # @return [void]
      def generate_for_token(type, value, _context = nil, _escaped = nil, target: engine)
        case type
        when :text
          target.send(:add_text, value)
        when :code, :expr_block_end
          # Escaping is delegated to Rails' output buffer, so the closing
          # `end` of an output block (:expr_block_end) is emitted as plain
          # code rather than herb's paren-balancing add_expression_block_end.
          target.send(:add_code, value)
        when :expr
          indicator = @escape ? '==' : '='
          target.send(:add_expression, indicator, value)
        when :expr_escaped
          indicator = @escape ? '=' : '=='
          target.send(:add_expression, indicator, value)
        when :expr_block
          indicator = @escape ? '==' : '='
          target.send(:add_expression_block, indicator, value)
        when :expr_block_escaped
          indicator = @escape ? '=' : '=='
          target.send(:add_expression_block, indicator, value)
        end
      end

      # Groups everything between a top-level block's sentinels into one
      # [:block, tokens] entry. Inside a block, the sentinels around an opaque
      # construct are kept as markers for the tree builder.
      def optimize_tokens(unoptimized_tokens)
        tokens = super
        optimized_tokens = []
        block_count = 0
        current_block = []

        tokens.each do |token|
          if token[0] == :block_start
            current_block << [:opaque_open] if token[2] == :opaque && block_count.positive?
            block_count += 1
          elsif token[0] == :block_end
            block_count -= 1
            current_block << [:opaque_close] if token[2] == :opaque && block_count.positive?

            if block_count.zero?
              optimized_tokens << [:block, current_block]
              current_block = []
            end
          elsif block_count.zero?
            optimized_tokens << token
          else
            current_block << token
          end
        end

        optimized_tokens
      end

      protected

      # A live partial's compiler sits where its render does. The element
      # stack is Herb's own ivar, which has no writer.
      #
      # @param parent [Compiler] The compiler of the file that renders the partial
      # @param enclosing [Array<Enclosing>] The constructs around the render
      # @return [void]
      def enter(parent, enclosing)
        self.enclosing = enclosing
        self.stream_sites = parent.stream_sites
        self.row_root = parent.row_root
        @element_stack = parent.element_stack.dup
      end

      # @return [Hash{Symbol=>String}] Where each stream is rendered, file:line,
      #   shared with the template's other compilers
      attr_accessor :stream_sites

      # @return [Herb::AST::HTMLOpenTagNode, nil] The open tag of the stream
      #   row being compiled, until its key is put in
      attr_accessor :row_root

      # @return [Array<String>] The names of the open elements (Herb's ivar)
      attr_reader :element_stack

      # @return [Integer] The scope ids handed out so far, unique across the
      #   template and every partial in it
      attr_accessor :scope_count

      private

      # @return [LiveCable::Rendering::Renderer]
      attr_reader :engine

      # @return [Boolean] Herb's escape option
      attr_reader :escape

      # @return [Boolean]
      attr_reader :structured

      # @return [LiveCable::Rendering::LivePartials::Inliner, nil]
      attr_reader :live_partials

      # @return [LiveCable::Rendering::HelperIndex, nil]
      attr_reader :helpers

      # @return [LiveCable::Rendering::LineMap::Marks, nil]
      attr_reader :marks

      # @return [String, nil]
      attr_reader :file

      # @return [LiveCable::Rendering::TreeBuilder::Structure, nil] The tag for
      #   the code token the next control node emits
      attr_accessor :next_tag

      # @return [Boolean] Whether the next if node is an elsif
      attr_accessor :in_subsequent

      # @return [Boolean] Whether a part with output came before
      attr_accessor :output_seen

      # @return [Array(String, Hash{Integer=>Array<String>}, Hash{Symbol=>Hash}), nil]
      #   The tree the last structured block built
      attr_accessor :built_tree

      # @return [Array<Enclosing>] The loops, rows and opaque constructs around
      #   the node being visited
      attr_accessor :enclosing

      # @return [Hash{Herb::AST::ERBBlockNode=>Herb::AST::HTMLElementNode}]
      #   Each stream call whose container has been checked, until it is visited
      attr_reader :stream_containers

      # @return [Hash{Herb::AST::HTMLOpenTagNode=>String}] The open tags to give
      #   a live-stream attribute, and the stream each one holds
      attr_reader :unnamed_containers

      # @return [String, nil] Why the last block couldn't be built as a tree
      attr_accessor :unsupported

      # Copies a live partial's tokens in place of the <%= render %> tag, inside
      # a block that yields once (see LivePartials). The partial compiles on its
      # own first, as Rails would compile it, so its whitespace is its own.
      #
      # Inside a control block its markup joins the block's tree; at the top of
      # the template it becomes a tree of its own, or a collection's loop.
      #
      # @param node [Herb::AST::ERBContentNode] The <%= render %> tag
      # @param site [LiveCable::Rendering::LivePartials::Site]
      # @return [void]
      def inline_partial(node, site)
        # What Herb does before an output tag; these ivars are Herb's
        if @trim_next_whitespace && @pending_leading_whitespace
          restore_pending_leading_whitespace!
          @pending_leading_whitespace = nil
          @trim_next_whitespace = false
          @last_trim_consumed_newline = false
        end

        opening, closing, unkeyed = partial_structure(node, site)

        nested = self.class.new(engine, { escape: }, structured:, live_partials: live_partials.nested(site.file),
          marks:, file: site.file.template.identifier, helpers: helpers && site.file.helpers)
        nested_enclosing = enclosing
        nested_enclosing += [Enclosing.new(:loop, 'render collection:', location(node), unkeyed)] if site.collection?
        nested.enter(self, nested_enclosing)
        nested.scope_count = scope_count
        site.file.ast.accept(nested)
        self.scope_count = nested.scope_count

        tokens << [:block_start, "\n"]
        tokens << [:code, site.opening, opening || current_context]
        tokens.concat(nested.tokens)
        tokens << [:code, site.closing, closing || current_context]
        tokens << [:block_end, "\n", :partial_end]

        @last_trim_consumed_newline = false
        @trim_next_whitespace = true if right_trim?(node)
      end

      # @param node [Herb::AST::ERBContentNode] The <%= render %> tag
      # @param site [LiveCable::Rendering::LivePartials::Site]
      # @return [Array(Structure, Structure, UnkeyedLoop), nil] The tags for the partial's
      #   opening and closing code, and a collection's UnkeyedLoop, or nil when not structuring
      def partial_structure(node, site)
        return unless structuring?

        if site.collection?
          body = partial_body(site.file)
          key = key_code_for(body, [site.as])
          unkeyed = unkeyed_loop(node, body, key, [site.as])
          [Structure.new([[:loop_open, next_scope_id, key, unkeyed]]), Structure.new([[:loop_close]]), unkeyed]
        else
          [Structure.new([[:partial_open, next_scope_id, site.file.virtual_path]]), Structure.new([[:partial_close]])]
        end
      end

      # @param file [LiveCable::Rendering::LivePartials::PartialFile]
      # @return [Array<Herb::AST::Node>] The partial's top-level nodes, without comments
      def partial_body(file)
        file.ast.children.grep_v(Herb::AST::ERBCommentNode)
      end

      # After a live partial, Herb's whitespace rules see an output tag, not
      # the line break its sentinel token carries. Like the next method, it
      # reads Herb's own ivar, which has no reader.
      #
      # @return [Boolean]
      def at_line_start?
        return @last_trim_consumed_newline if partial_end?(tokens.last)

        super
      end

      # @return [Boolean]
      def preceding_token_ends_with_newline?
        return @last_trim_consumed_newline if tokens.length >= 2 && partial_end?(tokens[-2])

        super
      end

      # Herb pads code with newlines to keep generated lines on template
      # lines; LineMap does that for parts, and padding would add parts.
      #
      # @return [void]
      def keep_line_count(*, **); end

      # @return [void]
      def keep_span_line_count(*, **); end

      # Herb chomps a trimmed statement's code by replacing its string, and
      # marks find code by identity. The index is Herb's ivar.
      #
      # @param keep [Boolean]
      # @return [void]
      def settle_pending_trim_newline!(keep)
        keeping_mark(@pending_trim_newline_index) { super }
      end

      # @return [void]
      def drop_pending_trim_newline!
        keeping_mark(@pending_trim_newline_index) { super }
      end

      # @param index [Integer, nil] The token Herb may replace the code of
      # @yield Lets Herb replace it
      # @return [void]
      def keeping_mark(index)
        before = tokens[index]&.at(1) if index
        yield
        marks&.moved(before, tokens[index][1]) if before
      end

      # @param token [Array, nil]
      # @return [Boolean]
      def partial_end?(token)
        token && token[0] == :block_end && token[2] == :partial_end
      end

      # Records where the Ruby of the tokens a tag added came from. A block
      # tag's closing `end` comes from its end tag.
      #
      # @param node [Herb::AST::Node] The tag
      # @param start [Integer] The index of the first token it added
      # @param end_node [Herb::AST::Node, nil] The tag that closes it
      # @return [void]
      def locate(node, start, end_node = nil)
        return unless marks && node.content

        (start...tokens.length).each do |index|
          type, code, *rest = tokens[index]
          next unless TreeBuilder::CODE_TYPES.include?(type) && !marks.located?(code)
          # The id the compiler gives a stream's row isn't the template's, and TreeBuilder looks for it unmarked
          next if code.equal?(Streams::KEY)

          # A frozen string literal can be shared by several tokens
          tokens[index] = [type, code = code.dup, *rest] if code.frozen?
          source = type == :expr_block_end && end_node&.content ? end_node : node
          marks.locate(code, file, *tag_lines(source))
        end
      end

      # @param node [Herb::AST::Node] A tag
      # @return [Array(Integer, Integer)] The line its Ruby starts on, and how many it spans
      def tag_lines(node)
        value = node.content.value
        [node.content.location.start.line + value[/\A\s*/].count("\n"), value.strip.count("\n") + 1]
      end

      # @return [Boolean]
      def structuring?
        structured && enclosing.none? { |construct| %i[helper begin].include?(construct.kind) }
      end

      # Emits a top-level block as a node when it opens with a branch or a
      # loop the tree can hold, and as one HTML part otherwise.
      #
      # A block that comes before any output may hold the component's root
      # element, which gets the root attributes inserted into its markup, so
      # it stays HTML.
      #
      # @param block_tokens [Array<Array>]
      # @return [void]
      def generate_block(block_tokens)
        if output_seen && structured_block?(block_tokens) && tree_built?(block_tokens)
          return generate_tree(block_tokens)
        end

        stream = block_tokens.find { |type, _, context| type == :code && stream_open?(context) }
        unbuilt_stream!(stream[2].ops.first, block_tokens) if stream

        emit_tokens(block_tokens.reject { |token| OPAQUE_MARKERS.include?(token[0]) }, engine)
        engine.send(:finish_method, :block)
      end

      # @param block_tokens [Array<Array>]
      # @return [Boolean]
      def tree_built?(block_tokens)
        self.built_tree = build_tree(block_tokens)
        true
      rescue TreeBuilder::Unsupported => e
        self.unsupported = e.message
        false
      end

      # @param block_tokens [Array<Array>]
      # @return [void]
      def generate_tree(block_tokens)
        warn_about_fields(block_tokens)
        code, statics, streams = built_tree
        engine.send(:add_tree, code, statics, streams)
        engine.send(:finish_method, :tree)
      end

      # @param context [Symbol, Structure, nil] A code token's context
      # @return [Boolean]
      def stream_open?(context)
        context.is_a?(Structure) && context.ops.first.first == :stream_open
      end

      # A block with a stream never falls back to HTML: the stream's rows
      # would have nowhere to go.
      #
      # @param op [Array] The block's :stream_open op
      # @param block_tokens [Array<Array>]
      # @raise [CompileError]
      # @return [void]
      def unbuilt_stream!(op, block_tokens)
        _, _, name, _, _, at = op
        reason = if !output_seen
                   'is in a block that opens the template, which renders to one HTML string. Put the ' \
                     "template's content in a root element"
                 elsif !structured_block?(block_tokens)
                   "is in a block the compiler can't split into a tree. Put it directly inside an " \
                     'if, unless or case, or at the top of the template'
                 elsif unsupported == 'control flow leaves a scope early'
                   "is in a block that uses next, break, return, redo, retry or throw, which can't be split " \
                     'into a tree. Remove them from the block and the row'
                 elsif unsupported == 'conditional used as a value'
                   'is in a conditional used as a value (`x = if …`). Write the conditional as its own tag'
                 else
                   "is in a block the compiler can't split into a tree (#{unsupported})"
                 end

        raise CompileError, "#{at}: stream :#{name} #{reason}"
      end

      # @param block_tokens [Array<Array>]
      # @return [Array(String, Hash{Integer=>Array<String>}, Hash{Symbol=>Hash})]
      #   The code, the statics and the streams (see TreeBuilder#build)
      # @raise [LiveCable::Rendering::TreeBuilder::Unsupported]
      def build_tree(block_tokens)
        TreeBuilder.new(
          block_tokens,
          raw_expression: ->(type) { raw_expression?(type) },
          opaque_code: lambda { |opaque_tokens|
            engine.send(:buffer_code_for) { |target| emit_tokens(opaque_tokens, target) }
          }
        ).build
      end

      # @param block_tokens [Array<Array>]
      # @return [Boolean]
      def structured_block?(block_tokens)
        first = block_tokens.find { |type, value| type != :text || !value.empty? }
        return false unless first && OPENING_TYPES.include?(first[0]) && first[2].is_a?(Structure)

        %i[cond_open loop_open partial_open stream_open helper_open].include?(first[2].ops.first.first)
      end

      # @param token_list [Array<Array>]
      # @param target [LiveCable::Rendering::Renderer]
      # @return [void]
      def emit_tokens(token_list, target)
        token_list.each do |type, value, context, escaped|
          generate_for_token(type, value, context, escaped, target:)
        end
      end

      # Mirrors Renderer#add_rails_expression: an expression goes through the
      # buffer unescaped when its indicator is == or escaping is on.
      #
      # @param type [Symbol] :expr or :expr_escaped
      # @return [Boolean]
      def raw_expression?(type)
        indicator = if type == :expr
                      escape ? '==' : '='
                    else
                      escape ? '=' : '=='
                    end

        indicator == '==' || escape
      end

      # @param node [Herb::AST::ERBIfNode, Herb::AST::ERBUnlessNode]
      # @yield Visits the branches
      # @return [void]
      def conditional(node)
        self.next_tag = Structure.new([[:cond_open], [:branch, next_scope_id]])
        visit_erb_control_node(node) do
          yield
          close_with(node.end_node, :cond_close)
        end
      end

      # @param node [Herb::AST::ERBCaseNode, Herb::AST::ERBCaseMatchNode]
      # @return [void]
      def case_conditional(node)
        self.next_tag = Structure.new([[:cond_open]])
        visit_erb_control_node(node) do
          visit_all(node.conditions)
          visit(node.else_clause)
          close_with(node.end_node, :cond_close)
        end
      end

      # @param node [Herb::AST::Node] The node that opens the branch
      # @yield Visits the branch's body
      # @return [void]
      def branch(node, &)
        self.next_tag = Structure.new([[:branch, next_scope_id]])
        visit_erb_control_node(node, &)
      end

      # @param node [Herb::AST::ERBIfNode, Herb::AST::ERBElseNode, nil]
      # @return [void]
      def visit_subsequent(node)
        return unless node

        self.in_subsequent = node.is_a?(Herb::AST::ERBIfNode)
        visit(node)
      end

      # @param node [Herb::AST::ERBBlockNode, Herb::AST::ERBForNode, Herb::AST::ERBWhileNode, Herb::AST::ERBUntilNode]
      # @yield Visits the loop's body
      # @return [void]
      def visit_loop(node)
        body = node.respond_to?(:body) ? node.body : node.statements
        variables = loop_variables(node)
        key = key_code_for(body, variables)
        unkeyed = unkeyed_loop(node, body, key, variables)
        self.next_tag = Structure.new([[:loop_open, next_scope_id, key, unkeyed]])

        enclosed(:loop, loop_label(node), node, unkeyed) do
          visit_erb_control_node(node) do
            yield
            close_with(node.end_node, :loop_close)
          end
        end
      end

      # A stream's row compiles like a loop body, tagged :stream_open and
      # :stream_close so the tree builder gives it code of its own.
      #
      # @param node [Herb::AST::ERBBlockNode] The live_stream_for tag
      # @param call [Streams::Call]
      # @return [void]
      def visit_stream(node, call)
        check_stream_placement!(call)
        unless stream_containers.delete(node)
          call.error!("live_stream_for :#{call.name} must be the only content of the element " \
                      'around it, such as a <ul>')
        end

        if (other = stream_sites[call.name])
          call.error!("stream :#{call.name} is also rendered at #{other}: a template renders each stream " \
                      'from one place')
        end
        stream_sites[call.name] = call.location

        root, user_id_code = stream_row_root(node, call)
        scope = next_scope_id
        outer_root = row_root
        self.row_root = root

        enclosed(:row, "the row of stream :#{call.name}", node) do
          wrap_block do
            self.next_tag = Structure.new([[:stream_open, scope, call.name, call.param, user_id_code, call.location]])
            visit_erb_control_node(node) do
              visit_all(node.body)
              close_with(node.end_node, :stream_close)
            end
          end
        end
      ensure
        self.row_root = outer_root
      end

      # @param node [Herb::AST::ERBContentNode, Herb::AST::ERBBlockNode] An output tag
      # @param sources [Array<String>] The helpers to look for
      # @return [Herb::AST::HTMLElementNode, nil] The element Herb sees the helper in it write
      def helper_element(node, sources)
        return unless helpers && node.tag_opening.value.start_with?('<%=')

        element = helpers.element_for(node)
        element if element && sources.include?(element.element_source)
      end

      # Herb finds a helper inside a condition too (`tag.li(…) if item`), where
      # it may not be called.
      #
      # @param node [Herb::AST::ERBContentNode, Herb::AST::ERBBlockNode] An output tag
      # @return [Boolean] Whether the tag, up to its block's end, is one method call
      def whole_call?(node)
        code = node.content.value
        code = "#{code}\n#{node.end_node&.content&.value}" if node.is_a?(Herb::AST::ERBBlockNode)
        parsed = Prism.parse(code)
        call = parsed.value.statements.body.first if parsed.success? && parsed.value.statements.body.one?
        return false unless call.is_a?(Prism::CallNode)

        !node.is_a?(Herb::AST::ERBBlockNode) || call.block.is_a?(Prism::BlockNode)
      end

      # @param node [Herb::AST::ERBBlockNode]
      # @return [Boolean]
      def structured_helper?(node)
        return false unless helpers && whole_call?(node)

        element = helper_element(node, STRUCTURED_HELPERS)
        writes_once = element ? element.close_tag.is_a?(Herb::AST::ERBEndNode) : form_helper?(node)

        writes_once && structural_body?(node.body)
      end

      # @param node [Herb::AST::ERBBlockNode]
      # @return [Boolean] Whether it outputs one of Rails' form helpers with a do block
      def form_helper?(node)
        return false unless node.tag_opening.value.start_with?('<%=')

        parsed = Prism.parse("#{node.content.value}\nend")
        call = parsed.value.statements.body.first if parsed.success?

        call.is_a?(Prism::CallNode) && call.receiver.nil? && FORM_HELPERS.include?(call.name) &&
          call.block.is_a?(Prism::BlockNode)
      end

      # @param children [Array<Herb::AST::Node>, nil]
      # @return [Boolean] Whether a control block or a live partial sits in them, at any depth
      def structural_body?(children)
        Array(children).any? do |child|
          next true if STRUCTURAL_NODES.any? { |type| child.is_a?(type) }
          next true if child.is_a?(Herb::AST::ERBContentNode) && live_partials&.site_for(child)

          child.is_a?(Herb::AST::HTMLElementNode) && structural_body?(child.body)
        end
      end

      # Herb compiles the block tag and its end as it would for any block
      # helper, so whitespace is trimmed the same way; their tokens are then
      # tagged so the tree builder calls the helper around the body.
      #
      # @param node [Herb::AST::ERBBlockNode]
      # @return [void]
      def visit_structured_helper(node)
        start = tokens.length
        structure = [:helper_open, next_scope_id, next_scope_id, next_scope_id, construct_label(node)]

        # A stream inside would need its path through the helper's body
        wrap_block do
          enclosed(:tag_helper, construct_label(node), node) do
            Herb::Engine::Compiler.instance_method(:visit_erb_block_node).bind_call(self, node)
          end
        end

        opening = (start...tokens.length).find { |index| %i[expr_block expr_block_escaped].include?(tokens[index][0]) }
        closing = (start...tokens.length).reverse_each.find { |index| tokens[index][0] == :expr_block_end }
        tokens[opening] = [tokens[opening][0], tokens[opening][1], Structure.new([structure])]
        tokens[closing] = [:expr_block_end, tokens[closing][1], Structure.new([[:helper_close]]), tokens[closing][3]]
      end

      # @param call [Streams::Call]
      # @raise [CompileError] When the stream sits where it can't render once, as a tree
      # @return [void]
      def check_stream_placement!(call)
        unless structured
          call.error!("collection streams need structured blocks: stream :#{call.name} can't compile with " \
                      'structured: false')
        end

        construct = enclosing.last
        return unless construct

        reason = case construct.kind
                 when :loop, :row
                   'a stream needs exactly one container, so it renders once, outside any loop'
                 when :begin
                   'begin/rescue renders to one HTML string. Rescue in a component method instead'
                 else
                   'a stream has to be outside any block helper. Use a plain element: `<form live-form="…">` ' \
                   'instead of `form_with`, or `<section class="…">` instead of `tag.section do`'
                 end

        where = construct.kind == :row ? construct.label : "`#{construct.label}`"
        call.error!("stream :#{call.name} can't sit inside #{where} (#{construct.location}): #{reason}")
      end

      # The element whose sole content is a stream is its container. It gets a
      # live-stream attribute naming the stream; one the template writes must
      # name it, statically.
      #
      # @param node [Herb::AST::HTMLElementNode]
      # @raise [CompileError]
      # @return [void]
      def check_stream_container(node)
        open_tag = node.open_tag
        body = significant_children(node.body)
        stream = body.first if body.one? && body.first.is_a?(Herb::AST::ERBBlockNode)
        call = Streams::Call.call_node(stream) if stream
        name = call.arguments&.arguments&.first if call
        name = name.unescaped if name.is_a?(Prism::SymbolNode)
        name = nil unless name.is_a?(String) && name.match?(Streams::NAME)
        attribute = live_stream_attribute(open_tag)
        at = location(node)

        unless call
          return unless attribute

          if node.body.any? { |child| child.is_a?(Herb::AST::ERBBlockNode) && Streams::Call.call_node(child) }
            raise CompileError, "#{at}: an element with live-stream must contain nothing but its " \
                                'live_stream_for call (whitespace and ERB comments aside)'
          end

          value = static_attribute_value(attribute) || 'name'
          raise CompileError, "#{at}: <#{node.tag_name&.value} live-stream=\"#{value}\"> has no live_stream_for " \
                              "call: its only content must be <%= live_stream_for :#{value} do |row| %>…<% end %>"
        end

        tag = node.tag_name&.value&.downcase
        problem = if !open_tag.is_a?(Herb::AST::HTMLOpenTagNode)
                    'its container opens with a conditional tag. Write one open tag, with a dynamic class ' \
                      'if it must differ'
                  elsif (reason = STREAM_CONTAINER_TAGS[tag])
                    "can't use a <#{tag}> as its container: #{reason}"
                  elsif (foreign = (element_stack + [tag]).find { |ancestor| FOREIGN_TAGS.include?(ancestor) })
                    "can't sit inside <#{foreign}>: its rows would be parsed as #{foreign.upcase} elements"
                  elsif attribute && (value = static_attribute_value(attribute)).nil?
                    "needs a static live-stream on its container, written live-stream=\"#{name}\""
                  elsif attribute && value != name
                    "is in <#{tag} live-stream=\"#{value}\">: its live-stream must be \"#{name}\""
                  end

        raise CompileError, "#{at}: stream :#{name} #{problem}" if problem && name

        stream_containers[stream] = node
        unnamed_containers[open_tag] = name if name && !attribute
      end

      # @param open_tag [Herb::AST::Node]
      # @return [Herb::AST::HTMLAttributeNode, nil]
      def live_stream_attribute(open_tag)
        return unless open_tag.respond_to?(:children)

        open_tag.children.grep(Herb::AST::HTMLAttributeNode).find { |attribute| attribute_name(attribute) == 'live-stream' }
      end

      # @param attribute [Herb::AST::HTMLAttributeNode]
      # @return [String, nil] Its value, or nil when ERB writes any of it
      def static_attribute_value(attribute)
        children = attribute.value&.children || []
        return unless children.all?(Herb::AST::LiteralNode)

        children.map(&:content).join
      end

      # The one element a stream's row renders, which gets the row's key as
      # its id unless it has an id of its own. A live partial's element
      # counts, since the partial is inlined.
      #
      # @param node [Herb::AST::ERBBlockNode] The live_stream_for tag
      # @param call [Streams::Call]
      # @return [Array(Herb::AST::HTMLOpenTagNode, String)] The open tag to
      #   put the key in (nil when the row has its own id), and Ruby that
      #   reads the row's own id (nil when it has none, or it is a partial's)
      def stream_row_root(node, call)
        row_names = [call.param]
        element, variables = row_element(node.body, live_partials, call, row_names)
        open_tag = element.open_tag
        unless open_tag.is_a?(Herb::AST::HTMLOpenTagNode)
          call.error!("the row of stream :#{call.name} opens its element with a conditional tag: write one " \
                      'open tag, with a dynamic class if it must differ')
        end

        id = open_tag.children.grep(Herb::AST::HTMLAttributeNode).find { |attribute| attribute_name(attribute) == 'id' }
        return [open_tag, nil] unless id

        if static_attribute_value(id)
          call.error!("the row of stream :#{call.name} has a static id, which every row would share. Remove " \
                      'it, and each row gets its dom id as its id')
        end

        code = attribute_value_code(id, variables)
        unless code
          call.error!("the row of stream :#{call.name} has an id that reads more than " \
                      "`#{variables.join('`, `')}`. Remove it, and each row gets its dom id as its id, or " \
                      "declare `stream :#{call.name}, dom_id: ->(#{call.param}) { … }`")
        end

        # row_element returns other names for a partial's element
        [nil, variables.equal?(row_names) ? code : nil]
      end

      # Code tags write nothing, so they may sit around the element
      #
      # @param children [Array<Herb::AST::Node>] The row's body
      # @param inliner [LivePartials::Inliner, nil] Inlines the partials the body renders
      # @param call [Streams::Call]
      # @param variables [Array<Symbol>] The names that hold the row there
      # @return [Array(Herb::AST::HTMLElementNode, Array<Symbol>)] The element, and the names that hold the row in it
      def row_element(children, inliner, call, variables)
        significant = significant_children(children, code: true)
        child = significant.first

        if significant.one?
          return [child, variables] if child.is_a?(Herb::AST::HTMLElementNode)

          site = inliner.site_for(child) if inliner && child.is_a?(Herb::AST::ERBContentNode)
          if site && !site.collection?
            return row_element(partial_body(site.file), inliner.nested(site.file), call, site.file.signature.names)
          end
        end

        found = if significant.empty?
                  'it renders nothing'
                elsif !significant.one?
                  "it has #{significant.size} at its top level"
                elsif child.is_a?(Herb::AST::HTMLTextNode)
                  'it is bare text'
                else
                  "it is `#{child.respond_to?(:content) ? child.content.value.strip : child.class.name}`, which " \
                    "the compiler can't see into. Write the row's root element in the template and render " \
                    'the partial inside it, or make the partial a live partial'
                end

        call.error!("the row of stream :#{call.name} must render exactly one element: #{found}")
      end

      # @param children [Array<Herb::AST::Node>, nil]
      # @param code [Boolean] Whether code tags, which write nothing, are left out too
      # @return [Array<Herb::AST::Node>] The children, without whitespace and comments
      def significant_children(children, code: false)
        Array(children).reject do |child|
          child.is_a?(Herb::AST::WhitespaceNode) || child.is_a?(Herb::AST::ERBCommentNode) ||
            (child.is_a?(Herb::AST::HTMLTextNode) && child.content.strip.empty?) ||
            (code && child.is_a?(Herb::AST::ERBContentNode) && !child.tag_opening.value.include?('='))
        end
      end

      # @param end_node [Herb::AST::ERBEndNode, nil]
      # @param op [Symbol] :cond_close or :loop_close
      # @return [void]
      def close_with(end_node, op)
        return unless end_node

        self.next_tag = Structure.new([[op]])
        visit(end_node)
      end

      # The extra sentinel pair every block gets, as it always has. An opaque
      # block's pair is marked so the tree builder can capture it.
      #
      # @param marker [Symbol, nil] :opaque or nil
      # @yield Visits the block
      # @return [void]
      def wrap_block(marker = nil)
        tokens << [:block_start, "\n", marker]
        yield
        tokens << [:block_end, "\n", marker]
      end

      # @param kind [Symbol] :loop, :row, :helper, :tag_helper or :begin
      # @param label [String] How an error names the construct
      # @param node [Herb::AST::Node] The construct's tag
      # @param unkeyed [UnkeyedLoop, nil] A loop's, when it has no row keys
      # @yield Visits the construct
      # @return [void]
      def enclosed(kind, label, node, unkeyed = nil)
        self.enclosing += [Enclosing.new(kind, label, location(node), unkeyed)]
        yield
      ensure
        self.enclosing = enclosing[0...-1]
      end

      # @param node [Herb::AST::Node]
      # @return [String] file:line, for a compile error
      def location(node)
        file = live_partials&.identifier || engine.send(:identifier) || 'template'
        "#{file}:#{node.location.start.line}"
      end

      # @param node [Herb::AST::ERBBlockNode]
      # @return [String] The block helper's name, as an error names it
      def construct_label(node)
        code = node.content.value.strip.sub(/\A[a-z_]\w*\s*=(?!=)\s*/, '')
        code[/\A[\w.:]+[?!]?/] || code
      end

      # @param node [Herb::AST::ERBBlockNode, Herb::AST::ERBForNode, Herb::AST::ERBWhileNode, Herb::AST::ERBUntilNode]
      # @return [String] The loop's name, as an error names it
      def loop_label(node)
        case node
        when Herb::AST::ERBBlockNode then block_call(node.content.value.strip).name.to_s
        when Herb::AST::ERBForNode then 'for'
        when Herb::AST::ERBWhileNode then 'while'
        else 'until'
        end
      end

      # @param start [Integer] The token index the construct starts at
      # @return [void]
      def mark_opaque(start)
        opening = (start...tokens.length).find { |index| tokens[index][0] == :block_start }
        closing = (start...tokens.length).reverse_each.find { |index| tokens[index][0] == :block_end }
        return unless opening && closing

        tokens[opening] = [:block_start, "\n", :opaque]
        tokens[closing] = [:block_end, "\n", :opaque]
      end

      # @param tag [LiveCable::Rendering::TreeBuilder::Structure]
      # @return [void]
      def tag_code_token(tag)
        token = tokens.last
        return unless token && token[0] == :code

        tokens[-1] = [:code, token[1], tag]
      end

      # @param node [Herb::AST::ERBBlockNode]
      # @return [Boolean]
      def iteration?(node)
        return false if node.tag_opening.value.include?('=')
        return false if node.rescue_clause || node.else_clause || node.ensure_clause

        call = block_call(node.content.value.strip)
        !call.nil? && ITERATION_METHODS.include?(call.name)
      end

      # The call that owns the block a block tag opens, parsed with the block
      # closed, or nil.
      #
      # @param code [String] The block tag's Ruby
      # @return [Prism::CallNode, nil]
      def block_call(code)
        ["\nend", "\n}"].each do |closer|
          result = Prism.parse("#{code}#{closer}")
          next unless result.success?

          statement = result.value.statements.body.first
          return statement if statement.is_a?(Prism::CallNode) && statement.block.is_a?(Prism::BlockNode)
        end

        nil
      end

      # The variables a loop binds for each row: a block's parameters or a
      # for loop's index. A while or until loop binds none.
      #
      # @param node [Herb::AST::ERBBlockNode, Herb::AST::ERBForNode, Herb::AST::ERBWhileNode, Herb::AST::ERBUntilNode]
      # @return [Array<Symbol>]
      def loop_variables(node)
        code = node.content&.value.to_s.strip

        case node
        when Herb::AST::ERBBlockNode
          block_call(code)&.block&.locals || []
        when Herb::AST::ERBForNode
          result = Prism.parse("#{code}\nend")
          result.success? ? result.value.locals : []
        else
          []
        end
      end

      # @return [Integer]
      def next_scope_id
        id = scope_count
        self.scope_count += 1
        id
      end

      # A loop with no row key gets checked while warnings are on, unless
      # it has no variables a key could read, it iterates a literal or a
      # constant, whose rows never shift, or its rows are live(...) calls, which the client
      # matches by the child's live id.
      #
      # @param node [Herb::AST::Node] The loop's tag
      # @param body [Array<Herb::AST::Node>, nil] The loop's body
      # @param key [String, nil] Its key code
      # @param variables [Array<Symbol>] The loop's variables
      # @return [UnkeyedLoop, nil]
      def unkeyed_loop(node, body, key, variables)
        return if key || variables.empty? || !LiveCable.configuration.warn_unkeyed_loops
        return if node.is_a?(Herb::AST::ERBBlockNode) && fixed_rows?(block_call(node.content.value.strip))

        element = sole_child(body)
        return if element.is_a?(Herb::AST::ERBContentNode) && live_call(element)

        UnkeyedLoop.new(location(node), variables.first, matched: dynamic_key?(element))
      end

      # @param call [Prism::CallNode, nil] The call a loop's block is passed to
      # @return [Boolean] Whether every render gives the loop the same rows
      def fixed_rows?(call)
        return false unless call

        receiver = call.receiver
        case receiver
        when Prism::IntegerNode
          Array(call.arguments&.arguments).all?(Prism::IntegerNode)
        when Prism::ConstantReadNode, Prism::ConstantPathNode
          # Not find_each, whose constant is a model
          call.name.start_with?('each')
        else
          literal?(receiver)
        end
      end

      # @param element [Herb::AST::Node, nil] The one node a loop's body renders
      # @return [Boolean] Whether the page matches the rows by an id or
      #   live-key, though the compiler can't key the loop by it
      def dynamic_key?(element)
        return false unless element.is_a?(Herb::AST::HTMLElementNode)

        attribute = key_attribute(element)
        !attribute.nil? && static_attribute_value(attribute).nil?
      end

      # @param node [Prism::Node, nil]
      # @return [Boolean] Whether it is a literal with no Ruby that varies, such as %w[s m] or (1..3)
      def literal?(node)
        return false unless node

        node = node.body.body.first while node.is_a?(Prism::ParenthesesNode) && node.body&.body&.one?
        return false unless LITERAL_COLLECTIONS.any? { |type| node.is_a?(type) }

        node.compact_child_nodes.all? do |child|
          next literal?(child) if LITERAL_COLLECTIONS.any? { |type| child.is_a?(type) }

          LITERAL_NODES.any? { |type| child.is_a?(type) }
        end
      end

      # @return [void]
      def note_field
        enclosing.each { |construct| construct.unkeyed&.found_field }
      end

      # @param node [Herb::AST::HTMLElementNode]
      # @return [Boolean] Whether it is a field that holds what the user sets
      def field_element?(node)
        return false unless enclosing.any?(&:unkeyed)
        return false unless node.tag_name && UnkeyedLoop.field_tag?(node.tag_name.value)

        type = open_tag_attributes(node).find { |attribute| attribute_name(attribute) == 'type' }
        !STATELESS_INPUT_TYPES.include?(type && static_attribute_value(type)&.downcase)
      end

      # @param node [Herb::AST::ERBContentNode]
      # @return [Boolean] Whether it is an output tag inside an unkeyed loop
      def output_tag?(node)
        enclosing.any?(&:unkeyed) && node.content && node.tag_opening.value.start_with?('<%=')
      end

      # The fields warning for each unkeyed loop of a block built as a tree
      #
      # @param block_tokens [Array<Array>]
      # @return [void]
      def warn_about_fields(block_tokens)
        block_tokens.each do |type, _, context|
          next unless type == :code && context.is_a?(Structure)

          context.ops.each { |op, *args| args[2]&.warn_about_fields if op == :loop_open }
        end
      end

      # @param body [Array<Herb::AST::Node>, nil] A loop's body
      # @return [Herb::AST::Node, nil] The one node it renders, if it renders one
      def sole_child(body)
        significant = Array(body).reject do |child|
          child.is_a?(Herb::AST::WhitespaceNode) || child.is_a?(Herb::AST::ERBCommentNode) ||
            (child.is_a?(Herb::AST::HTMLTextNode) && child.content.strip.empty?) ||
            !child.class.name.start_with?('Herb::AST::HTML', 'Herb::AST::ERB')
        end

        significant.first if significant.one?
      end

      # The key of a loop's rows: the live-key or id of the one element its
      # body renders, when that attribute has Ruby in it. Nothing else may sit
      # in the body, because the key is read before the body runs.
      #
      # @param body [Array<Herb::AST::Node>, nil] The loop's body
      # @param variables [Array<Symbol>] The loop's variables
      # @return [String, nil] Ruby that computes a row's key
      def key_code_for(body, variables)
        return if variables.empty?

        element = sole_child(body)
        if element.is_a?(Herb::AST::ERBContentNode) || element.is_a?(Herb::AST::ERBBlockNode)
          key = live_call_key_code(element, variables) if element.is_a?(Herb::AST::ERBContentNode)
          return key if key

          element = whole_call?(element) ? helper_element(element, KEYED_HELPERS) : nil
        end
        return unless element.is_a?(Herb::AST::HTMLElementNode)

        attribute = key_attribute(element)
        attribute && attribute_value_code(attribute, variables)
      end

      # @param element [Herb::AST::HTMLElementNode]
      # @return [Herb::AST::HTMLAttributeNode, nil] Its live-key or id
      def key_attribute(element)
        open_tag_attributes(element).find { |attribute| KEY_ATTRIBUTES.include?(attribute_name(attribute)) }
      end

      # @param element [Herb::AST::HTMLElementNode]
      # @return [Array<Herb::AST::HTMLAttributeNode>] None when its open tag is a conditional
      def open_tag_attributes(element)
        return [] unless [Herb::AST::HTMLOpenTagNode, Herb::AST::ERBOpenTagNode].include?(element.open_tag.class)

        element.open_tag.children.grep(Herb::AST::HTMLAttributeNode)
      end

      # The key of a row that is only a live(...) call: the live id of the
      # child it renders, when its name and id: read only the loop's variables.
      #
      # @param node [Herb::AST::ERBContentNode]
      # @param variables [Array<Symbol>] The loop's variables
      # @return [String, nil] Ruby that computes a row's key
      def live_call_key_code(node, variables)
        call = live_call(node) or return

        name, options = call.arguments&.arguments
        id = live_call_id(options)
        # id: alone passes the variable named id
        id_code = id.is_a?(Prism::ImplicitNode) ? id.value.name.to_s : id&.slice
        return unless name && id && pure_node?(name, variables) && pure_read?(id_code, variables)

        "[(#{name.slice}\n).to_s, '/', LiveCable::Component.resolve_id((#{id_code}\n)).to_s].join"
      end

      # @param node [Herb::AST::ERBContentNode]
      # @return [Prism::CallNode, nil] The live(...) call, when the output tag is only that
      def live_call(node)
        return unless node.tag_opening.value.start_with?('<%=')

        result = Prism.parse(node.content.value.strip)
        call = result.value.statements.body.first if result.success? && result.value.statements.body.one?
        call if call.is_a?(Prism::CallNode) && call.name == :live && call.receiver.nil? && call.block.nil?
      end

      # @param options [Prism::Node, nil] The live(...) call's second argument
      # @return [Prism::Node, nil] The value it passes as id:, an ImplicitNode for a bare id:
      def live_call_id(options)
        return unless options.is_a?(Prism::KeywordHashNode)

        options.elements.find do |element|
          element.is_a?(Prism::AssocNode) && element.key.is_a?(Prism::SymbolNode) && element.key.unescaped == 'id'
        end&.value
      end

      # @param attribute [Herb::AST::HTMLAttributeNode]
      # @return [String]
      def attribute_name(attribute)
        attribute.name.children.map { |child| child.respond_to?(:content) ? child.content : '' }.join.downcase
      end

      # @param attribute [Herb::AST::HTMLAttributeNode]
      # @param variables [Array<Symbol>] The loop's variables
      # @return [String, nil]
      def attribute_value_code(attribute, variables)
        return unless attribute.value

        parts = attribute.value.children.map do |child|
          case child
          when Herb::AST::LiteralNode
            child.content.inspect
          when Herb::AST::ERBContentNode
            code = child.content.value.strip
            return nil unless child.tag_opening.value.start_with?('<%=') && pure_read?(code, variables)

            "(#{code}\n).to_s"
          when Herb::AST::RubyLiteralNode
            code = child.content.strip
            return nil unless pure_read?(code, variables)

            "(#{code}\n).to_s"
          else
            return nil
          end
        end

        return unless parts.any? { |part| part.end_with?('.to_s') }

        "[#{parts.join(', ')}].join"
      end

      # @param code [String]
      # @param variables [Array<Symbol>] The loop's variables
      # @return [Boolean]
      def pure_read?(code, variables)
        result = Prism.parse(code)
        result.success? && pure_node?(result.value, variables)
      end

      # @param node [Prism::Node]
      # @param variables [Array<Symbol>] The loop's variables
      # @return [Boolean]
      def pure_node?(node, variables)
        return false unless KEY_NODES.any? { |type| node.is_a?(type) }
        return variables.include?(node.name) if node.is_a?(Prism::LocalVariableReadNode)

        if node.is_a?(Prism::CallNode)
          return false if node.block
          return variables.include?(node.name) if node.variable_call?
          return false if node.receiver.nil? && !RECEIVERLESS_KEY_CALLS.include?(node.name)
          return false if node.name.end_with?('=', '!')
        end

        node.compact_child_nodes.all? { |child| pure_node?(child, variables) }
      end
    end
  end
end
