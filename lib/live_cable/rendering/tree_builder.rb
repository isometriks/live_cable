# frozen_string_literal: true

require 'prism'

module LiveCable
  module Rendering
    # Turns the tokens of one top-level control block into Ruby that builds
    # the block's node (see Tree) instead of writing HTML, and collects the
    # statics of every scope inside it.
    #
    # The compiler tags the code token that opens or closes each branch and
    # loop body with a Structure, so the control flow itself is emitted as the
    # template wrote it and only the tagged points add bookkeeping:
    #
    #   <% if open %><p><%= title %></p><% else %><p>Closed</p><% end %>
    #
    #   __lc_1 = { "t" => nil }
    #   if open
    #   __lc_2 = []; __lc_1 = { "t" => 0, "d" => __lc_2 }
    #   __lc_2 << __lc_esc((title))
    #   else
    #   __lc_3 = []; __lc_1 = { "t" => 1, "d" => __lc_3 }
    #   end
    #   __lc_1
    #
    # Text goes into the statics of the scope it sits in and never reaches the
    # generated code. A construct the tree cannot split, such as a block
    # helper (`<%= form_with do %>`) or `content_for`, arrives between
    # :opaque_open and :opaque_close tokens and is captured to one HTML value.
    #
    # A collection stream (see Streams) is a loop whose row body is built
    # into code of its own, for a method on the renderer class, and whose
    # value in the tree is a call that returns the stream's node:
    #
    #   __lc_2 << __lc_stream(:messages, 1)
    #
    # Raises Unsupported when the block uses control flow that would leave a
    # scope's values out of step with its statics (next, break, return, ...),
    # or when the tokens are not shaped as expected; the compiler then emits
    # the block as a plain HTML part, as it always has.
    class TreeBuilder
      class Unsupported < StandardError; end

      # @!attribute ops
      #   @return [Array<Array>] [:cond_open], [:branch, scope_id], [:cond_close],
      #     [:loop_open, scope_id, key_code, unkeyed_loop], [:loop_close],
      #     [:partial_open, scope_id, virtual_path], [:partial_close] around a
      #     live partial, and [:stream_open, scope_id, name, param,
      #     user_id_code, location], [:stream_close] around a stream's row
      Structure = Data.define(:ops)

      ESCAPING_CONTROL_FLOW = /(?<![.:\w])(?:next|break|redo|retry|return|throw)\b/
      ESCAPING_KEYWORDS = %i[KEYWORD_NEXT KEYWORD_BREAK KEYWORD_REDO KEYWORD_RETRY KEYWORD_RETURN].freeze
      CONDITIONAL_KEYWORD = /\A\s*(?:if|unless|case)\b/
      CODE_TYPES = %i[code expr expr_escaped expr_block expr_block_escaped expr_block_end].freeze
      EXPRESSION_TYPES = %i[expr expr_escaped].freeze

      # last is what the scope's code wrote last: :text, :expr, :loop, :helper,
      # :partial, :node, :code, a CodeValue, a Conditional or nil
      Scope = Struct.new(:id, :var, :statics, :last)
      # tails holds each branch's last value, by its scope id, for a helper's blank body
      Conditional = Struct.new(:var, :tails)
      # The variable that holds a code tag's value
      CodeValue = Struct.new(:var)
      Loop = Struct.new(:id, :rows, :keys, :unkeyed)
      HelperFrame = Struct.new(:var, :tail_scope, :label, :outer, :tail_var)
      StreamFrame = Struct.new(:name, :scope, :param, :user_id_code, :location, :path, :outer_src, :virtual_path,
        :key_id)

      # @param tokens [Array<Array>] The block's tokens
      # @param raw_expression [Proc] (type) -> Boolean, whether an expression
      #   token is appended without escaping
      # @param opaque_code [Proc] (tokens) -> String, Ruby that writes the
      #   tokens to @output_buffer the way a plain part would
      def initialize(tokens, raw_expression:, opaque_code:)
        @tokens = tokens
        @raw_expression = raw_expression
        @opaque_code = opaque_code
        @stack = []
        @statics = {}
        @src = +''
        @root_var = nil
        @counter = 0
        @partials = []
        @partial_paths = []
        @streams = {}
      end

      # @return [Array(String, Hash{Integer=>Array<String>}, Hash{Symbol=>Hash})]
      #   The code, the statics, and each stream's path and row code
      def build
        index = 0

        while index < tokens.length
          type, value, context = tokens[index]

          case type
          when :text then add_text(value)
          when :code then add_code(value, context)
          when :expr_block, :expr_block_escaped, :expr_block_end
            # A structured helper's tags; any other block helper arrives opaque
            unsupported!("unexpected #{type} token") unless context.is_a?(Structure)
            add_code(value, context)
          when *EXPRESSION_TYPES then add_expression(type, value)
          when :opaque_open then index = add_opaque(index)
          else unsupported!("unexpected #{type} token")
          end

          index += 1
        end

        unsupported!('unbalanced block') unless stack.empty? && root_var

        src << root_var << "\n"

        [src, statics, streams]
      end

      private

      # @return [Array<Array>] The block's tokens
      attr_reader :tokens

      # @return [Proc]
      attr_reader :raw_expression

      # @return [Proc]
      attr_reader :opaque_code

      # @return [Array<Scope, Conditional, Loop, StreamFrame>] The open conditionals, loops, streams and scopes
      attr_reader :stack

      # @return [Hash{Integer=>Array<String>}]
      attr_reader :statics

      # @return [String] The code built so far, or a stream row's while it is built
      attr_accessor :src

      # @return [String, nil] The variable that holds the block's node
      attr_accessor :root_var

      # @return [Integer] The variables named so far
      attr_accessor :counter

      # @return [Array<Scope, nil>] The open live partials, each with its own
      #   scope at the top of the template or nil inside a block
      attr_reader :partials

      # @return [Array<String, nil>] The virtual path of each open live partial
      attr_reader :partial_paths

      # @return [Hash{Symbol=>Hash}] Each stream built so far, with its path and row code
      attr_reader :streams

      # @param text [String]
      # @return [void]
      def add_text(text)
        return if text.empty?

        # Ruby reads a CRLF in the source of a plain part as LF, so the
        # statics do the same.
        current_scope.statics.last << text.gsub("\r\n", "\n")
        current_scope.last = :text
      end

      # @param code [String]
      # @param structure [Structure, Symbol, nil] The token's context
      # @return [void]
      def add_code(code, structure)
        unless structure.is_a?(Structure)
          check_control_flow(code)
          return add_plain_code(code)
        end

        op, *args = structure.ops.first
        return open_stream(*args) if op == :stream_open
        return close_stream if op == :stream_close
        return open_helper(code, *args) if op == :helper_open
        return close_helper(code) if op == :helper_close

        # `x = if ...` would take its value from the bookkeeping below
        if op == :cond_open && !code.match?(CONDITIONAL_KEYWORD)
          unsupported!('conditional used as a value')
        end

        structure.ops.each { |op, *args| before(op, *args) }
        emit(code)
        structure.ops.each { |op, *args| after(op, *args) }
      end

      # In a helper's body the tag's value is kept, as it may be the body's
      # last (see #tail_code), when the tag is whole statements.
      #
      # @param code [String] A code tag that opens or closes nothing
      # @return [void]
      def add_plain_code(code)
        kept = stack.last.is_a?(Scope) && !code.strip.empty?
        value = CodeValue.new(next_var) if kept && stack.any?(HelperFrame) && Prism.parse(code).success?

        emit(value ? "#{value.var} = begin; #{code}\nend" : code)
        stack.last.last = value || :code if kept
      end

      # @param op [Symbol]
      # @param args [Array] The op's arguments
      # @return [void]
      def before(op, *args)
        case op
        when :cond_open
          var = next_var
          src << "#{var} = { '#{Tree::SCOPE}' => nil }\n"
          stack << Conditional.new(var, {})
        when :branch
          close_branch if stack.last.is_a?(Scope)
          unsupported!('branch outside a conditional') unless stack.last.is_a?(Conditional)
        when :cond_close
          close_branch if stack.last.is_a?(Scope)
        when :loop_open
          rows = next_var
          keys = args[1] ? next_var : nil
          src << "#{rows} = []\n"
          src << "#{keys} = []\n" if keys
          stack << Loop.new(args[0], rows, keys, args[2])
        when :loop_close
          close_scope
        when :partial_open
          partial_paths << args[1]
          open_partial(args[0])
        end
      end

      # A live partial's markup joins the scope it is rendered in. One at the
      # top of the template is a scope of its own, which is always taken.
      #
      # @param id [Integer] The partial's scope id
      # @return [void]
      def open_partial(id)
        unless stack.empty?
          partials << nil
          return
        end

        scope = open_scope(id)
        src << "#{scope.var} = []\n"
        partials << scope
      end

      # @return [void]
      def close_partial
        partial_paths.pop
        scope = partials.pop
        unless scope
          # Its variables are its block's own, so what follows can't read them
          current_scope.last = :partial
          return
        end

        unsupported!('partial closed out of order') unless stack.last.equal?(scope)
        stack.pop

        node = next_var
        src << "#{node} = { '#{Tree::SCOPE}' => #{scope.id}, '#{Tree::VALUES}' => #{scope.var} }\n"
        finish(node)
      end

      # @param op [Symbol]
      # @param args [Array] The op's arguments
      # @return [void]
      def after(op, *args)
        case op
        when :partial_close
          close_partial
        when :branch
          scope = open_scope(args[0])
          src << "#{scope.var} = []; "
          src << "#{stack[-2].var} = { '#{Tree::SCOPE}' => #{scope.id}, '#{Tree::VALUES}' => #{scope.var} }\n"
        when :cond_close
          conditional = stack.pop
          unsupported!('end without a conditional') unless conditional.is_a?(Conditional)
          finish(conditional.var, conditional)
        when :loop_open
          loop_frame = stack.last
          scope = open_scope(args[0])
          src << "#{scope.var} = []; #{loop_frame.rows} << #{scope.var}\n"
          src << "#{loop_frame.keys} << (#{args[1]}).to_s\n" if loop_frame.keys
        when :loop_close
          loop_frame = stack.pop
          unsupported!('end without a loop') unless loop_frame.is_a?(Loop)

          node = next_var
          src << "#{node} = { '#{Tree::SCOPE}' => #{loop_frame.id}, '#{Tree::ROWS}' => #{loop_frame.rows} }\n"

          if loop_frame.keys
            # Keys that repeat cannot tell rows apart, so such a loop is sent
            # as an unkeyed one and its rows are matched by position.
            keys = loop_frame.keys
            src << "#{node}['#{Tree::KEYS}'] = #{keys} if #{keys}.uniq.length == #{keys}.length\n"
          end
          # A loop with fields has already warned
          src << loop_frame.unkeyed.row_check(loop_frame.rows) if loop_frame.unkeyed && !loop_frame.unkeyed.fields?

          finish(node, :loop)
        end
      end

      # The row is built like a loop body, into code of its own. The path is
      # each enclosing scope with the index its next value lands at, which is
      # where the stream's value goes, since nothing else joins that scope
      # until the stream's value has.
      #
      # @param scope_id [Integer] The row's scope
      # @param name [Symbol] The stream's name
      # @param param [Symbol] The row's block parameter
      # @param user_id_code [String, nil] Ruby that reads the row's own id
      # @param location [String] file:line of the live_stream_for tag
      # @return [void]
      def open_stream(scope_id, name, param, user_id_code, location)
        unsupported!('stream inside a loop') if stack.any? { |frame| frame.is_a?(Loop) || frame.is_a?(StreamFrame) }

        path = stack.grep(Scope).map { |scope| [scope.id, scope.statics.length - 1] }
        stack << StreamFrame.new(name, scope_id, param, user_id_code, location, path, src, partial_paths.last)
        self.src = +''

        scope = open_scope(scope_id)
        src << "#{scope.var} = []\n"
      end

      # @return [void]
      def close_stream
        scope = stack.pop
        frame = stack.pop
        unsupported!('stream closed out of order') unless scope.is_a?(Scope) && frame.is_a?(StreamFrame)

        scope.statics.first.sub!(/\A\s+/, '')
        scope.statics.last.sub!(/\s+\z/, '')

        streams[frame.name] = {
          scope: frame.scope, path: frame.path, param: frame.param, code: src << scope.var << "\n",
          user_id_code: frame.user_id_code, location: frame.location, virtual_path: frame.virtual_path,
          key_id: frame.key_id || false
        }
        self.src = frame.outer_src

        finish("__lc_stream(#{frame.name.inspect}, #{frame.scope})")
      end

      # The helper is called as written, with the body's code inside its
      # block. The block writes nothing and returns a marker, so the helper's
      # HTML splits into its open and close tags (see PartialRenderer).
      #
      # At the top of the template the helper is a scope of its own, which
      # holds its tags and its body, like a live partial's.
      #
      # @param code [String] The helper's call, up to its block's parameters
      # @param outer_scope [Integer] The helper's own scope, at the top of the template
      # @param body_scope [Integer]
      # @param tail_scope [Integer] The scope of what a blank body renders
      # @param label [String] The helper's name
      # @return [void]
      def open_helper(code, outer_scope, body_scope, tail_scope, label)
        check_control_flow(code)
        if stack.empty?
          outer = open_scope(outer_scope)
          src << "#{outer.var} = []\n"
        end
        var = next_var
        body = Scope.new(body_scope, next_var, [+''])
        tail_var = next_var
        src << "#{body.var} = []\n#{tail_var} = nil\n"
        src << "#{var} = #{code}\n__lc_helper_run do\n"
        stack << HelperFrame.new(var, tail_scope, label, outer, tail_var)
        statics[body_scope] = body.statics
        stack << body
      end

      # A body that renders blank is replaced, as capture replaces it, by
      # what the block returned last (see #tail_code).
      #
      # @param code [String] The block's end
      # @return [void]
      def close_helper(code)
        body = stack.pop
        frame = stack.pop
        unsupported!('helper closed out of order') unless body.is_a?(Scope) && frame.is_a?(HelperFrame)

        # The tail reads the body's own variables, so it is taken inside the block
        blank = body.statics.all? { |static| static.match?(/\A[[:space:]]*\z/) }
        if blank
          tail = tail_code(body) or unsupported!("a helper's body that may render blank ends with code")
          src << "#{frame.tail_var} = #{tail}\n"
        end

        src << "end\n" << code << "\n"
        tags = next_var
        src << "#{tags} = __lc_helper_split(#{frame.var}, #{frame.label.inspect})\n"
        add_value("#{tags}[0]")

        node = "{ '#{Tree::SCOPE}' => #{body.id}, '#{Tree::VALUES}' => #{body.var} }"
        if blank
          statics[frame.tail_scope] = [+'', +'']
          tail = "{ '#{Tree::SCOPE}' => #{frame.tail_scope}, '#{Tree::VALUES}' => [#{frame.tail_var}] }"
          node = "__lc_helper_body(#{node}, #{tail})"
        end
        add_value(node)
        add_value("#{tags}[1]")
        current_scope.last = :helper
        return unless frame.outer

        stack.pop
        finish("{ '#{Tree::SCOPE}' => #{frame.outer.id}, '#{Tree::VALUES}' => #{frame.outer.var} }")
      end

      # What `capture` writes for a blank body: the block's last value, when
      # it is a String. The last statement here is the body's last text, its
      # last value, a code tag, a loop (which returns its collection), a
      # helper (whose tags make the body not blank), a live partial (blank, as
      # the body is), or a conditional, whose value is its branch's last.
      #
      # @param scope [Scope]
      # @return [String, nil] Ruby for the value, or nil when it can't be known
      def tail_code(scope)
        case scope.last
        when :text then scope.statics.last.inspect
        when :expr then "#{scope.var}.last"
        when :loop, :helper, :partial, nil then "''"
        when CodeValue then "(#{scope.last.var}.is_a?(String) ? __lc_esc(#{scope.last.var}) : '')"
        when Conditional
          tails = scope.last.tails
          return if tails.value?(nil)

          branches = tails.map { |id, code| "when #{id} then #{code}" }.join("\n")
          "(case #{scope.last.var}['#{Tree::SCOPE}']\n#{branches}\nelse ''\nend)"
        end
      end

      # @param type [Symbol] :expr or :expr_escaped
      # @param code [String]
      # @return [void]
      def add_expression(type, code)
        return add_key_id if code == Streams::KEY && !raw_expression.call(type) && key_id_slot?

        check_control_flow(code)
        method = raw_expression.call(type) ? '__lc_raw' : '__lc_esc'
        add_value("#{method}((#{code}\n))")
        current_scope.last = :expr
      end

      # The id the compiler gives a stream's row is its key, which the row's
      # node and ops carry already, so the row's values leave it out.
      #
      # @return [Boolean]
      def key_id_slot?
        frame = stack[-2]
        frame.is_a?(StreamFrame) && !frame.key_id && current_scope.statics.length == 1
      end

      # @return [void]
      def add_key_id
        stack[-2].key_id = true
        current_scope.statics << +''
      end

      # @param start [Integer] The index of the :opaque_open token
      # @return [Integer] The index of its :opaque_close token
      def add_opaque(start)
        depth = 0
        index = start

        loop do
          index += 1
          unsupported!('unterminated opaque region') if index >= tokens.length

          case tokens[index][0]
          when :opaque_open then depth += 1
          when :opaque_close
            break if depth.zero?

            depth -= 1
          end
        end

        captured = tokens[(start + 1)...index].reject { |token| %i[opaque_open opaque_close].include?(token[0]) }
        captured.each { |type, value| check_control_flow(value) if CODE_TYPES.include?(type) }

        code = opaque_code.call(captured)
        declare_locals(code)
        add_value("__lc_capture do\n#{code}\nend")
        current_scope.last = :expr

        index
      end

      # A variable the captured code assigns (`<% c = capture do %>`, a
      # begin/rescue that sets a total) is declared outside the capture block
      # first, so it outlives the block the way it would in a plain part.
      #
      # @param code [String]
      # @return [void]
      def declare_locals(code)
        result = Prism.parse(code)
        unsupported!('captured code does not parse') unless result.success?

        result.value.locals.each do |name|
          src << "#{name} = nil if false\n" unless name.start_with?('__lc_')
        end
      end

      # @param code [String]
      # @return [void]
      def check_control_flow(code)
        unsupported!('control flow leaves a scope early') if code.match?(ESCAPING_CONTROL_FLOW) && escapes?(code)
      end

      # Lexed, because a tag's code needn't parse on its own
      #
      # @param code [String]
      # @return [Boolean] Whether it has one of the keywords, or calls throw, outside strings, symbols and labels
      def escapes?(code)
        tokens = Prism.lex(code).value.map(&:first)

        [nil, *tokens].each_cons(2).any? do |before, token|
          next false if %i[SYMBOL_BEGIN DOT AMPERSAND_DOT].include?(before&.type)

          ESCAPING_KEYWORDS.include?(token.type) || (token.type == :IDENTIFIER && token.value == 'throw')
        end
      end

      # @param code [String] Ruby for the value
      # @return [void]
      def add_value(code)
        scope = current_scope
        src << "#{scope.var} << #{code}\n"
        scope.statics << +''
      end

      # @param var [String] The variable that holds a finished node
      # @param kind [Symbol, Conditional] What wrote it, for the scope's last statement
      # @return [void]
      def finish(var, kind = :node)
        if stack.empty?
          unsupported!('more than one block') if root_var
          self.root_var = var
        else
          add_value(var)
          current_scope.last = kind
        end
      end

      # @param id [Integer]
      # @return [Scope]
      def open_scope(id)
        scope = Scope.new(id, next_var, [+''], nil)
        statics[id] = scope.statics
        stack << scope
        scope
      end

      # @return [void]
      def close_branch
        scope = stack.last
        close_scope
        stack.last.tails[scope.id] = tail_code(scope) if stack.last.is_a?(Conditional)
      end

      # @return [void]
      def close_scope
        scope = stack.pop
        unsupported!('scope closed out of order') unless scope.is_a?(Scope)
      end

      # @return [Scope]
      def current_scope
        scope = stack.last
        unsupported!('content outside a branch or loop body') unless scope.is_a?(Scope)

        scope
      end

      # @param code [String]
      # @return [void]
      def emit(code)
        src << code << "\n"
      end

      # @return [String]
      def next_var
        self.counter += 1
        "__lc_#{counter}"
      end

      # @param reason [String]
      # @raise [Unsupported]
      # @return [void]
      def unsupported!(reason)
        raise Unsupported, reason
      end
    end
  end
end
