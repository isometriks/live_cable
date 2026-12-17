# frozen_string_literal: true

module LiveCable
  module Rendering
    # Maps the lines of a template's part methods back to the template and
    # the live partials inlined into it, for backtraces.
    #
    # A part's code doesn't keep the template's lines: a tree part adds its
    # own bookkeeping, and a live partial's code sits inside the template's.
    # So the compiler follows each tag's Ruby with a comment naming the file
    # and line it came from (see Marks), and an error raised in a part method
    # has its frames there replaced with frames at those lines.
    class LineMap
      MARK = '#__lc_line'
      MARK_LINE = /\A#__lc_line (\d+) (\d+) (\d+) (\d+)\z/
      PART_LABEL = /\Arender_part_(\d+)\z/
      ROW_LABEL = /\A__lc_stream_row_(\d+)\z/
      LOCATIONS = Concurrent::Map.new

      # Lines of part code that hold one tag's Ruby, and the source lines it came from
      Span = Struct.new(:from, :to, :file, :line, :lines)

      # Records the file and line of each tag's Ruby while a template
      # compiles, and adds the comment that carries them to the code.
      class Marks
        # @return [Array<String>] The template, then each live partial inlined into it
        attr_reader :files

        # @param file [String] The template's identifier
        def initialize(file)
          @files = [file]
          @sources = {}.compare_by_identity
        end

        # @param code [String] A token's Ruby, as the compiler holds it
        # @return [Boolean]
        def located?(code)
          sources.key?(code)
        end

        # @param code [String] A token's Ruby
        # @param file [String] The identifier of the file it came from
        # @param line [Integer] The line it starts on
        # @param lines [Integer] How many lines of the file it spans
        # @return [void]
        def locate(code, file, line, lines)
          files << file unless files.include?(file)
          sources[code] = [files.index(file), line, lines]
        end

        # @param from [String] Code that was located
        # @param to [String] The code that replaced it
        # @return [void]
        def moved(from, to)
          sources[to] = sources.delete(from) if !from.equal?(to) && sources.key?(from)
        end

        # @param token [Array] A compiler token
        # @return [Array] The token, with its Ruby followed by its mark when it has one
        def mark(token)
          type, code, *rest = token
          file, line, lines = sources[code]
          return token unless file

          [type, "#{code}\n#{MARK} #{file} #{line} #{lines} #{code.count("\n") + 1}\n", *rest]
        end

        private

        # @return [Hash{String=>Array(Integer, Integer, Integer)}] Each token's
        #   file index, line and line count, by the identity of its Ruby
        attr_reader :sources
      end

      # A real backtrace location at a file and line, so that Rails' error
      # page and backtrace cleaner treat it like any other.
      #
      # @param file [String]
      # @param line [Integer]
      # @return [Thread::Backtrace::Location]
      def self.location(file, line)
        LOCATIONS.compute_if_absent([file, line]) do
          name = "_#{file.delete_prefix("#{Rails.root}/").tr('^a-z_', '_')}"
          stub = Module.new
          stub.module_eval("def self.#{name} = caller_locations(0, 1).first", file, line) # rubocop:disable Style/EvalWithLocation
          stub.public_send(name)
        end
      end

      # @param parts [Array<Array(Symbol, String)>] Each part's type and code
      # @param files [Array<String>] The files the marks refer to
      # @param path [String] The file the part methods are compiled under
      # @param rows [Hash{Integer=>String}] Each stream row's code, by its scope
      def initialize(parts, files, path, rows = {})
        @files = files
        @path = path
        @spans = parts.map { |_, code| spans_in(code.to_s) }
        @row_spans = rows.transform_values { |code| spans_in(code) }
      end

      # Replaces the frames of this template's part methods in the error's
      # backtrace, and its causes', with the template or partial lines they
      # ran.
      #
      # @param error [Exception]
      # @return [void]
      def rewrite(error)
        seen = {}.compare_by_identity

        while error && !seen.key?(error)
          seen[error] = true
          locations = error.backtrace_locations
          error.set_backtrace(locations.map { |frame| source_location(frame) || frame }) if locations
          error = error.cause
        end
      end

      # A syntax error's message names the line of the part method Ruby
      # stopped at; this names the template or partial line instead.
      #
      # @param error [SyntaxError] Raised compiling a part's method, or a stream row's
      # @param index [Integer] The part's index, or the row's scope
      # @param row [Boolean] Whether the method is a stream row's
      # @return [String]
      def syntax_message(error, index, row: false)
        error.message.sub(/\A#{Regexp.escape(path)}:(\d+):/) do |prefix|
          file, line = source((row ? row_spans : spans)[index], Regexp.last_match(1).to_i)
          file ? "#{file}:#{line}:" : prefix
        end
      end

      private

      # @return [Array<String>]
      attr_reader :files

      # @return [String]
      attr_reader :path

      # @return [Array<Array<Span>>] Each part's marked spans, in order
      attr_reader :spans

      # @return [Hash{Integer=>Array<Span>}] Each stream row's marked spans, by its scope
      attr_reader :row_spans

      # @param code [String] A part's code
      # @return [Array<Span>]
      def spans_in(code)
        code.each_line.with_index(1).filter_map do |text, number|
          mark = MARK_LINE.match(text.chomp) or next
          file, line, lines, generated = mark.captures.map(&:to_i)
          Span.new(number - generated, number - 1, file, line, lines)
        end
      end

      # @param frame [Thread::Backtrace::Location]
      # @return [Thread::Backtrace::Location, nil] Where the frame's line came
      #   from, or nil for a frame outside this template's part and row methods
      def source_location(frame)
        return unless frame.path == path

        method_spans = if (part = PART_LABEL.match(frame.base_label))
                         spans[part[1].to_i]
                       elsif (row = ROW_LABEL.match(frame.base_label))
                         row_spans[row[1].to_i]
                       end
        file, line = source(method_spans, frame.lineno)
        self.class.location(file, line) if file
      end

      # A part method's lines outside any tag's Ruby, such as the method's own
      # or a tree's bookkeeping, belong to the next tag, or the last one.
      #
      # @param part_spans [Array<Span>, nil] The marked spans of a part or row method
      # @param lineno [Integer] A line of its method
      # @return [Array(String, Integer), nil] The file and line, or nil for a method without marks
      def source(part_spans, lineno)
        span = part_spans&.find { |candidate| lineno <= candidate.to } || part_spans&.last
        [files[span.file], span.line + (lineno - span.from).clamp(0, span.lines - 1)] if span
      end
    end
  end
end
