# frozen_string_literal: true

module LiveCable
  module Rendering
    # The wire format for the structured parts a .live.erb template compiles
    # control blocks into, and the operations on it.
    #
    # A control block at the top of a template (an if, unless, case, a loop)
    # renders to a node instead of an HTML string. The markup the block writes
    # is split at compile time into static strings, grouped by scope - one
    # scope per branch and one per loop body - and the node carries only the
    # values that fill the gaps between them:
    #
    #   <% if open %><p><%= title %></p><% else %><p>Closed</p><% end %>
    #
    #   statics: { 0 => ["<p>", "</p>"], 1 => ["<p>Closed</p>"] }
    #   node:    { "t" => 0, "d" => ["Hello"] }   # when open
    #            { "t" => 1, "d" => [] }          # otherwise
    #            { "t" => nil }                   # an if with no branch taken
    #
    # A loop holds one list of values per row, under the scope of its body,
    # and the row keys when the body declares them (live-key or id):
    #
    #   <% todos.each do |todo| %><li id="todo-<%= todo.id %>"><%= todo.title %></li><% end %>
    #
    #   statics: { 2 => ['<li id="todo-', '">', "</li>"] }
    #   node:    { "t" => 2, "r" => [["1", "Milk"], ["2", "Eggs"]], "k" => ["todo-1", "todo-2"] }
    #
    # A value is either an HTML string or a nested node, so branches and loops
    # nest as deeply as the template does. The keys are named below: SCOPE
    # ("t"), VALUES ("d"), ROWS ("r") and KEYS ("k").
    #
    # Statics are sent to a client once per template, and after the first
    # render a part carries a diff against the node the client already holds
    # rather than the whole node (see .diff). A node always has a SCOPE ("t")
    # key and a diff never does, which is how .apply tells them apart.
    #
    # A keyed loop's diff is a list of row ops (Op) under OPS ("o"), applied
    # in order:
    #
    #   { "o" => [["d", "todo-3", "todo-7"],             # DELETE these rows
    #             ["a", "todo-9", row],                  # APPEND
    #             ["p", "todo-8", row],                  # PREPEND
    #             ["i", "todo-6", row, "todo-2"],        # INSERT after todo-2
    #             ["m", "todo-1", "todo-6"],             # MOVE after todo-6 (nil: to the front)
    #             ["s", "todo-6", "todo-1", "todo-2"],   # SORT: these rows first, in this order
    #             ["u", "todo-2", { "1" => "Eggs" }],    # UPDATE: changed values, or a whole row
    #             ["r"]] }                               # RESET: drop every row
    #
    # An insert of a key already held replaces that row where it is, one
    # after a key not held appends, and an update, delete or sort of a key
    # not held skips it, so a sender that doesn't remember the rows (a
    # stream) can use the same ops. Rows a sort doesn't name follow the ones
    # it does, in their order.
    module Tree
      SCOPE = 't'
      VALUES = 'd'
      ROWS = 'r'
      KEYS = 'k'
      ROW_COUNT = 'n'
      OPS = 'o'
      STREAM = 'st'
      LIMIT = 'l'
      KEY_ID = 'ik'

      # Row op codes. Some share a letter with a node key, never its meaning.
      module Op
        DELETE = 'd'
        APPEND = 'a'
        PREPEND = 'p'
        INSERT = 'i'
        MOVE = 'm'
        SORT = 's'
        UPDATE = 'u'
        RESET = 'r'
      end

      # A collection stream's node, sent whole: a keyed loop with the stream's
      # name, so the client can find its container, its limit, and KEY_ID when
      # its rows' ids are their keys (see .render).
      class StreamNode < Hash
        # @param name [Symbol]
        # @param scope [Integer] The row's scope
        # @param rows [Hash{String=>Array}] Row values by key, in order
        # @param limit [Integer, nil]
        # @param key_id [Boolean] Whether the rows leave out the id that is their key
        # @param keep [Symbol] :first or :last, the rows kept under the limit
        # @return [StreamNode] With the first or last limit rows
        def self.build(name, scope, rows, limit, key_id: false, keep: :last)
          node = self[SCOPE => scope, STREAM => name.to_s, ROWS => rows.values, KEYS => rows.keys]
          node[KEY_ID] = 1 if key_id
          return node unless limit

          node[LIMIT] = limit
          node[ROWS] = node[ROWS].public_send(keep, limit)
          node[KEYS] = node[KEYS].public_send(keep, limit)
          node
        end
      end

      # What the server keeps where a stream's node was sent: never its rows.
      # A render that leaves the stream as the client holds it puts one in
      # the node too, which diffs to nothing against the one kept.
      class StreamPlaceholder < Hash
        # @param name [Symbol]
        # @param scope [Integer] The row's scope
        # @return [StreamPlaceholder]
        def self.for(name, scope)
          self[SCOPE => scope, STREAM => name.to_s, ROWS => [].freeze, KEYS => [].freeze].freeze
        end
      end

      module_function

      # @param node [Hash, String, nil] A node or an HTML string
      # @param statics [Hash{Integer=>Array<String>}] Statics by scope id
      # @return [String] The HTML the node stands for
      def render(node, statics)
        return node.to_s unless node.is_a?(Hash)

        scope = scope_of(node)
        return '' if scope.nil?

        template = statics.fetch(scope) { statics.fetch(scope.to_s) }

        # With KEY_ID, each row leaves out the id the compiler gave it, which is its key
        if loop?(node) && node[KEY_ID]
          keys = node[KEYS]
          node[ROWS].each_with_index.with_object(+'') do |(row, index), html|
            html << interleave(template, row, statics, CGI.escapeHTML(keys[index]))
          end
        elsif loop?(node)
          node[ROWS].map { |row| interleave(template, row, statics) }.join
        else
          interleave(template, node[VALUES], statics)
        end
      end

      # Whether the node renders only whitespace, as String#blank? sees it.
      # A stream is never blank.
      #
      # @param node [Hash, String, nil]
      # @param statics [Hash{Integer=>Array<String>}]
      # @return [Boolean]
      def blank?(node, statics)
        return node.to_s.match?(/\A[[:space:]]*\z/) unless node.is_a?(Hash)
        return false if node.key?(STREAM) || !node.key?(SCOPE)

        scope = scope_of(node)
        return true if scope.nil?

        rows = loop?(node) ? node[ROWS] : [node[VALUES]]
        return true if rows.empty?
        return false unless statics.fetch(scope) { statics.fetch(scope.to_s) }.all? { |s| blank?(s, statics) }

        rows.all? { |row| row.all? { |value| blank?(value, statics) } }
      end

      # The update that turns prev into current, or nil when they are equal.
      #
      # @param prev [Hash] The node the client holds
      # @param current [Hash] The node just rendered
      # @return [Hash, nil]
      def diff(prev, current)
        return diff_stream(prev, current) if current.is_a?(StreamPlaceholder)
        return current unless prev.is_a?(Hash) && current.is_a?(Hash) && !current.is_a?(StreamNode)
        return current if scope_of(prev) != scope_of(current) || loop?(prev) != loop?(current)
        return nil if scope_of(current).nil?

        loop?(current) ? diff_loop(prev, current) : wrap(VALUES, diff_values(prev[VALUES], current[VALUES]))
      end

      # Applies an update to a node, as the client does. An update with a
      # SCOPE key is a whole node and replaces what was there.
      #
      # @param stored [Hash, String, nil] What the client holds
      # @param update [Hash, String] A node, a diff or an HTML string
      # @return [Hash, String] The new node
      def apply(stored, update)
        return update unless update.is_a?(Hash) && !update.key?(SCOPE) && stored.is_a?(Hash)

        if loop?(stored)
          apply_loop(stored, update)
        else
          stored.merge(VALUES => apply_values(stored[VALUES], update[VALUES]))
        end
      end

      # @param node [Hash, String, nil] A part's node
      # @param path [Array<Array(Integer, Integer)>] Branch scope and value
      #   index per step, from a part's node down to a stream
      # @return [Hash, String, nil] What the node holds there, or nil when a
      #   step's branch isn't the one taken
      def node_at(node, path)
        path.reduce(node) do |current, (scope, index)|
          return nil unless branch_of?(current, scope)

          current[VALUES][index]
        end
      end

      # @param node [Hash, String, nil]
      # @param scope [Integer]
      # @return [Boolean] Whether the node is the branch with that scope
      def branch_of?(node, scope)
        node.is_a?(Hash) && !loop?(node) && scope_of(node) == scope
      end

      # @param node [Hash, String, nil] A part's node
      # @param path [Array<Array(Integer, Integer)>] The stream's path
      # @param placeholder [StreamPlaceholder]
      # @return [Hash, String, nil] The node with the stream at path, if it
      #   is there, replaced by its placeholder
      def without_stream_rows(node, path, placeholder)
        return node.is_a?(StreamNode) ? placeholder : node if path.empty?

        (scope, index), *rest = path
        return node unless branch_of?(node, scope)

        child = node[VALUES][index]
        replaced = without_stream_rows(child, rest, placeholder)
        return node if replaced.equal?(child)

        values = node[VALUES].dup
        values[index] = replaced
        node.merge(VALUES => values)
      end

      # @param path [Array<Array(Integer, Integer)>] The stream's path
      # @param update [Hash] A node or a diff
      # @return [Hash] The diff that puts update at path
      def path_diff(path, update)
        path.reverse.reduce(update) { |inner, (_, index)| { VALUES => { index.to_s => inner } } }
      end

      # Two diffs of one node as one. They never change the same value: a
      # stream's update goes where the part's own diff has nothing.
      #
      # @param base [Hash, nil] A part's diff, or nil when it didn't change
      # @param update [Hash] A diff from .path_diff
      # @raise [LiveCable::Error] when base replaces the node whole
      # @return [Hash]
      def merge_diff(base, update)
        return update if base.nil?
        raise LiveCable::Error, 'a stream update can only join a diff' if base.key?(SCOPE) || !update.key?(VALUES)

        base.merge(VALUES => base[VALUES].to_h.merge(update[VALUES]) { |_, own, other| merge_diff(own, other) })
      end

      # @param node [Hash, String, nil]
      # @param ids [Array<Integer>] Collects the ids
      # @return [Array<Integer>] The scope ids the node and its children use
      def scope_ids(node, ids = [])
        return ids unless node.is_a?(Hash)

        scope = scope_of(node)
        return ids if scope.nil?

        ids << scope
        rows = loop?(node) ? node[ROWS] : [node[VALUES]]
        rows.each { |row| row.each { |value| scope_ids(value, ids) } }
        ids
      end

      # @param node [Hash{String => Object}]
      # @return [Integer, String, nil] The scope id
      def scope_of(node)
        node[SCOPE]
      end

      # @param node [Hash{String => Object}]
      # @return [Boolean]
      def loop?(node)
        node.key?(ROWS)
      end

      # A key fills the first gap, ahead of the values
      #
      # @param template [Array<String>] The scope's statics
      # @param values [Array<String, Hash>] The values between them
      # @param statics [Hash{Integer=>Array<String>}]
      # @param key [String, nil] The row's escaped key, for a loop marked KEY_ID
      # @return [String]
      def interleave(template, values, statics, key = nil)
        html = String.new(template[0].to_s)
        offset = key ? 1 : 0
        html << key << template[1].to_s if key

        values.each_with_index do |value, index|
          html << render(value, statics) << template[index + offset + 1].to_s
        end

        html
      end

      # @param key [String]
      # @param value [Object, nil]
      # @return [Hash{String => Object}, nil]
      def wrap(key, value)
        value.nil? ? nil : { key => value }
      end

      # Values at the same index of the same scope, so the lists are always
      # the same length. Unchanged values are left out.
      #
      # @param prev [Array<String, Hash>]
      # @param current [Array<String, Hash>]
      # @return [Hash{String => Object}, nil] Changes by index
      def diff_values(prev, current)
        return nil if prev == current

        changes = {}

        current.each_with_index do |value, index|
          change = diff_value(prev[index], value)
          changes[index.to_s] = change unless change.nil?
        end

        changes.empty? ? nil : changes
      end

      # @param prev [String, Hash, nil]
      # @param value [String, Hash]
      # @return [String, Hash, nil]
      def diff_value(prev, value)
        if value.is_a?(Hash)
          prev.is_a?(Hash) || value.is_a?(StreamPlaceholder) ? diff(prev, value) : value
        else
          prev == value ? nil : value
        end
      end

      # A stream left as it was is only ever rendered where the client holds
      # it, so anything else there would lose the client's rows.
      #
      # @param prev [Hash, String, nil] What the client holds there
      # @param current [StreamPlaceholder]
      # @raise [LiveCable::Error] when the client doesn't hold the stream
      # @return [nil]
      def diff_stream(prev, current)
        return nil if prev == current

        raise LiveCable::Error, "stream :#{current[STREAM]} was left as the client holds it, but the client doesn't"
      end

      # @param prev [Hash{String => Object}]
      # @param current [Hash{String => Object}]
      # @return [Hash{String => Object}, nil]
      def diff_loop(prev, current)
        return current if prev.key?(KEYS) != current.key?(KEYS)

        current.key?(KEYS) ? diff_keyed_loop(prev, current) : diff_unkeyed_loop(prev, current)
      end

      # Rows are matched by position. The row count is sent when it changed;
      # a row the client has not seen comes whole, one it has as a diff.
      #
      # @param prev [Hash{String => Object}]
      # @param current [Hash{String => Object}]
      # @return [Hash{String => Object}, nil]
      def diff_unkeyed_loop(prev, current)
        update = {}
        update[ROW_COUNT] = current[ROWS].length if prev[ROWS].length != current[ROWS].length

        rows = {}

        current[ROWS].each_with_index do |row, index|
          if index < prev[ROWS].length
            change = diff_values(prev[ROWS][index], row)
            rows[index.to_s] = change unless change.nil?
          else
            rows[index.to_s] = row
          end
        end

        update[ROWS] = rows unless rows.empty?
        update.empty? ? nil : update
      end

      # Row ops that turn prev's rows into current's: one delete for the rows
      # that went, then, in the new order, an insert for each new row, a move
      # for each kept row outside the longest run already in order, and an
      # update for each kept row whose values changed. When the moves would
      # be bigger than the kept rows' new order, that order is sent as one
      # sort instead. When no row is kept the whole node is smaller, and
      # leaves the client nothing to anchor to.
      #
      # @param prev [Hash{String => Object}]
      # @param current [Hash{String => Object}]
      # @return [Hash{String => Object}, nil]
      def diff_keyed_loop(prev, current)
        return diff_keyed_rows(prev, current) if prev[KEYS] == current[KEYS]

        prev_rows = prev[KEYS].zip(prev[ROWS]).to_h
        current_keys = current[KEYS]
        current_index = current_keys.each_with_index.to_h
        kept, removed = prev[KEYS].partition { |key| current_index.key?(key) }

        return current if kept.empty?

        positions = kept.map { |key| current_index[key] }
        in_order = increasing_run(positions)
        moved = in_order.length == positions.length ? Set.new : (positions - in_order).to_set
        last_kept = positions.max
        ops = []
        moves = []
        after = nil

        current_keys.each_with_index do |key, index|
          row = current[ROWS][index]

          if prev_rows.key?(key)
            if moved.include?(index)
              moves << [Op::MOVE, key, after]
              ops << moves.last
            end

            change = diff_values(prev_rows[key], row)
            ops << [Op::UPDATE, key, change] unless change.nil?
          else
            ops << insert_op(key, row, after, appended: index > last_kept)
          end

          after = key
        end

        ops = sort_instead_of(moves, ops, positions.sort.map { |index| current_keys[index] }) unless moves.empty?
        ops.unshift([Op::DELETE, *removed]) unless removed.empty?
        ops.empty? ? nil : { OPS => ops }
      end

      # @param prev [Hash{String => Object}]
      # @param current [Hash{String => Object}] With the same keys as prev
      # @return [Hash{String => Array<Array>}, nil]
      def diff_keyed_rows(prev, current)
        ops = []

        current[KEYS].each_with_index do |key, index|
          change = diff_values(prev[ROWS][index], current[ROWS][index])
          ops << [Op::UPDATE, key, change] unless change.nil?
        end

        ops.empty? ? nil : { OPS => ops }
      end

      # @param moves [Array<Array>] The move ops in ops, at least one
      # @param ops [Array<Array>]
      # @param order [Array<String>] The kept rows' keys in their new order
      # @return [Array<Array>]
      def sort_instead_of(moves, ops, order)
        sort = [Op::SORT, *order]
        return ops if JSON.generate(sort).bytesize >= JSON.generate(moves).bytesize

        [sort, *ops.reject { |op| op[0] == Op::MOVE }]
      end

      # @param key [String]
      # @param row [Array<String, Hash>]
      # @param after [String, nil] The key of the row before it
      # @param appended [Boolean] Whether it comes after every kept row
      # @return [Array]
      def insert_op(key, row, after, appended:)
        if after.nil?
          [Op::PREPEND, key, row]
        elsif appended
          [Op::APPEND, key, row]
        else
          [Op::INSERT, key, row, after]
        end
      end

      # The values of a longest strictly increasing subsequence of positions.
      #
      # @param positions [Array<Integer>]
      # @return [Array<Integer>]
      def increasing_run(positions)
        return positions if positions == positions.sort

        tails = []
        previous = Array.new(positions.length)

        positions.each_with_index do |position, index|
          slot = tails.bsearch_index { |tail| positions[tail] >= position } || tails.length
          previous[index] = tails[slot - 1] if slot.positive?
          tails[slot] = index
        end

        run = []
        index = tails.last

        until index.nil?
          run.unshift(positions[index])
          index = previous[index]
        end

        run
      end

      # @param stored [Hash{String => Object}]
      # @param update [Hash{String => Object}]
      # @return [Hash{String => Object}]
      def apply_loop(stored, update)
        return apply_ops(stored, update[OPS] || []) if stored.key?(KEYS)

        changes = update[ROWS] || {}
        count = update.fetch(ROW_COUNT, stored[ROWS].length)

        rows = Array.new(count) do |index|
          change = changes[index.to_s]

          if change.is_a?(Array)
            change
          elsif change
            apply_values(stored[ROWS].fetch(index), change)
          else
            stored[ROWS].fetch(index)
          end
        end

        stored.merge(ROWS => rows)
      end

      # A node with LIMIT (a stream's limit) keeps at most that many rows: an
      # insert that adds one past it drops a row from the other end.
      #
      # @param stored [Hash{String => Object}] A keyed loop node
      # @param ops [Array<Array>]
      # @return [Hash{String => Object}]
      def apply_ops(stored, ops)
        keys = stored[KEYS].dup
        rows = keys.zip(stored[ROWS]).to_h
        limit = stored[LIMIT]

        ops.each do |code, key, *args|
          case code
          when Op::DELETE
            [key, *args].each { |gone| keys.delete(gone) if rows.delete(gone) }
          when Op::APPEND, Op::PREPEND, Op::INSERT
            added = !rows.key?(key)
            rows[key] = args[0]
            next unless added

            keys.insert(insert_position(code, keys, args[1]), key)
            rows.delete(code == Op::PREPEND ? keys.pop : keys.shift) if limit && keys.length > limit
          when Op::MOVE
            rows.fetch(key)
            keys.delete(key)
            keys.insert(args[0].nil? ? 0 : key_index(keys, args[0]) + 1, key)
          when Op::UPDATE
            rows[key] = args[0].is_a?(Array) ? args[0] : apply_values(rows[key], args[0]) if rows.key?(key)
          when Op::SORT
            named = [key, *args].uniq.select { |held| rows.key?(held) }
            keys = named + (keys - named)
          when Op::RESET
            keys.clear
            rows.clear
          end
        end

        stored.merge(ROWS => keys.map { |key| rows[key] }, KEYS => keys)
      end

      # @param code [String] Op::APPEND, Op::PREPEND or Op::INSERT
      # @param keys [Array<String>]
      # @param after [String, nil]
      # @return [Integer]
      def insert_position(code, keys, after)
        case code
        when Op::APPEND then keys.length
        when Op::PREPEND then 0
        else (keys.index(after) || (keys.length - 1)) + 1
        end
      end

      # @param keys [Array<String>]
      # @param key [String]
      # @return [Integer]
      # @raise [KeyError] when no row has the key
      def key_index(keys, key)
        keys.index(key) || raise(KeyError, "no row #{key}")
      end

      # @param values [Array<String, Hash>]
      # @param changes [Hash{String => Object}, nil] Changes by index
      # @return [Array<String, Hash>]
      def apply_values(values, changes)
        return values if changes.nil?

        values = values.dup

        changes.each do |index, change|
          index = index.to_i
          values[index] = apply(values[index], change)
        end

        values
      end
    end
  end
end
