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
      OPAQUE_MARKERS = %i[opaque_open opaque_close].freeze

      # @param engine [LiveCable::Rendering::Renderer]
      # @param options [Hash] Herb's compiler options
      # @param structured [Boolean] Whether top-level control blocks compile
      #   to nodes rather than HTML strings; specs turn it off to check both render the same HTML
      # @param live_partials [LivePartials::Inliner, nil] Inlines the live
      #   partials this file renders; nil compiles renders as plain calls
      # @param marks [LineMap::Marks, nil] Records where each tag's Ruby came
      #   from; nil leaves the code unmarked
      # @param file [String, nil] The identifier of the file being compiled
      def initialize(engine, options = {}, structured: true, live_partials: nil, marks: nil, file: marks&.files&.first)
        super(engine, options)

        @structured = structured
        @live_partials = live_partials
        @marks = marks
        @file = file
        @opaque_depth = 0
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

        if !structuring?
          wrap_block { super }
        elsif iteration?(node)
          wrap_block do
            visit_loop(node) { visit_all(node.body) }
          end
        else
          wrap_block(:opaque) do
            opaque { super }
          end
        end

        locate(node, start, node.end_node)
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
        opaque { super }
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

      # @return [Integer] How many opaque constructs enclose the node being visited
      attr_accessor :opaque_depth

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

      # @return [Array(String, Hash{Integer=>Array<String>}), nil] The tree
      #   the last structured block built
      attr_accessor :built_tree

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

        opening, closing = partial_structure(site)

        nested = self.class.new(engine, { escape: }, structured:, live_partials: live_partials.nested(site.file),
          marks:, file: site.file.template.identifier)
        nested.opaque_depth = opaque_depth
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

      # @param site [LiveCable::Rendering::LivePartials::Site]
      # @return [Array(Structure, Structure), nil] The tags for the partial's
      #   opening and closing code, or nil when not structuring
      def partial_structure(site)
        return unless structuring?

        if site.collection?
          key = key_code_for(partial_body(site.file), [site.as])
          [Structure.new([[:loop_open, next_scope_id, key]]), Structure.new([[:loop_close]])]
        else
          [Structure.new([[:partial_open, next_scope_id]]), Structure.new([[:partial_close]])]
        end
      end

      # @param file [LiveCable::Rendering::LivePartials::PartialFile]
      # @return [Array<Herb::AST::Node>] The partial's top-level nodes, without comments
      def partial_body(file)
        file.ast.children.reject do |child|
          child.is_a?(Herb::AST::ERBContentNode) && child.tag_opening.value.start_with?('<%#')
        end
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
        structured && opaque_depth.zero?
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

        emit_tokens(block_tokens.reject { |token| OPAQUE_MARKERS.include?(token[0]) }, engine)
        engine.send(:finish_method, :block)
      end

      # @param block_tokens [Array<Array>]
      # @return [Boolean]
      def tree_built?(block_tokens)
        self.built_tree = build_tree(block_tokens)
        true
      rescue TreeBuilder::Unsupported
        false
      end

      # @param _block_tokens [Array<Array>]
      # @return [void]
      def generate_tree(_block_tokens)
        code, statics = built_tree
        engine.send(:add_tree, code, statics)
        engine.send(:finish_method, :tree)
      end

      # @param block_tokens [Array<Array>]
      # @return [Array(String, Hash{Integer=>Array<String>})] The code and the statics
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
        return false unless first && first[0] == :code && first[2].is_a?(Structure)

        %i[cond_open loop_open partial_open].include?(first[2].ops.first.first)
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
        self.next_tag = Structure.new([[:loop_open, next_scope_id, key_code_for(body, loop_variables(node))]])

        visit_erb_control_node(node) do
          yield
          close_with(node.end_node, :loop_close)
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

      # @yield Visits the opaque construct
      # @return [void]
      def opaque
        self.opaque_depth += 1
        yield
      ensure
        self.opaque_depth -= 1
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

      # The key of a loop's rows: the live-key or id of the one element its
      # body renders, when that attribute has Ruby in it. Nothing else may sit
      # in the body, because the key is read before the body runs.
      #
      # @param body [Array<Herb::AST::Node>, nil] The loop's body
      # @param variables [Array<Symbol>] The loop's variables
      # @return [String, nil] Ruby that computes a row's key
      def key_code_for(body, variables)
        return if variables.empty?

        significant = Array(body).reject do |child|
          child.is_a?(Herb::AST::WhitespaceNode) ||
            (child.is_a?(Herb::AST::HTMLTextNode) && child.content.strip.empty?) ||
            !child.class.name.start_with?('Herb::AST::HTML', 'Herb::AST::ERB')
        end

        element = significant.first
        return unless significant.one?
        return live_call_key_code(element, variables) if element.is_a?(Herb::AST::ERBContentNode)
        return unless element.is_a?(Herb::AST::HTMLElementNode)

        attribute = element.open_tag.children.grep(Herb::AST::HTMLAttributeNode).find do |candidate|
          KEY_ATTRIBUTES.include?(attribute_name(candidate))
        end

        attribute && attribute_value_code(attribute, variables)
      end

      # The key of a row that is only a live(...) call: the live id of the
      # child it renders, when its name and id: read only the loop's variables.
      #
      # @param node [Herb::AST::ERBContentNode]
      # @param variables [Array<Symbol>] The loop's variables
      # @return [String, nil] Ruby that computes a row's key
      def live_call_key_code(node, variables)
        return unless node.tag_opening.value.start_with?('<%=')

        result = Prism.parse(node.content.value.strip)
        call = result.value.statements.body.first if result.success? && result.value.statements.body.one?
        return unless call.is_a?(Prism::CallNode) && call.name == :live && call.receiver.nil? && call.block.nil?

        name, options = call.arguments&.arguments
        id = live_call_id(options)
        # id: alone passes the variable named id
        id_code = id.is_a?(Prism::ImplicitNode) ? id.value.name.to_s : id&.slice
        return unless name && id && pure_node?(name, variables) && pure_read?(id_code, variables)

        "[(#{name.slice}\n).to_s, '/', LiveCable::Component.resolve_id((#{id_code}\n)).to_s].join"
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
