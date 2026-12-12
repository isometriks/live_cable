# frozen_string_literal: true

module LiveCable
  class Component
    module ReactiveQueries
      extend ActiveSupport::Concern

      WINDOW = %i[group having select order limit offset].freeze

      Fingerprint = Data.define(:digest, :version) do
        # @param relation [ActiveRecord::Relation]
        # @return [String]
        def self.digest(relation)
          ActiveSupport::Digest.hexdigest(relation.to_sql)
        end

        # Rails versions a grouped relation by its first group's row alone, and
        # a limited one by the count and newest row of a window a delete refills
        #
        # @param relation [ActiveRecord::Relation]
        # @return [LiveCable::Component::ReactiveQueries::Fingerprint]
        def self.for(relation)
          new(digest(relation), version(relation))
        end

        # @param relation [ActiveRecord::Relation]
        # @return [String]
        def self.version(relation)
          return relation.cache_key_with_version unless windowed?(relation)
          return relation.unscope(*WINDOW).cache_key_with_version unless rows_windowed?(relation)

          table = relation.arel_table
          window = relation.select(table[relation.klass.primary_key].as('lc_key'), table[:updated_at].as('lc_at'))
          rows = relation.klass.unscoped.from(window, :lc_window).pluck('lc_window.lc_key', 'lc_window.lc_at')
          ActiveSupport::Digest.hexdigest(rows.to_s)
        end

        # @param relation [ActiveRecord::Relation]
        # @return [Boolean]
        def self.rows_windowed?(relation)
          relation.group_values.empty? && !relation.distinct_value && !relation.eager_loading? &&
            relation.klass.primary_key.is_a?(String)
        end

        # @param relation [ActiveRecord::Relation]
        # @return [Boolean] whether it is grouped, limited or offset
        def self.windowed?(relation)
          relation.group_values.any? || !relation.limit_value.nil? || !relation.offset_value.nil?
        end
      end

      included do
        class_attribute :reactive_queries, default: {}.freeze
      end

      class_methods do
        # @api private
        # @return [Concurrent::Map{Symbol => Boolean}] whether each query's block
        #   left its relation unloaded the last time it rendered
        def unloaded_reactive_queries
          @unloaded_reactive_queries ||= Concurrent::Map.new
        end

        # @param name [Symbol]
        # @param scope [Proc] returns an ActiveRecord::Relation, run on the component
        # @param shared [nil] not supported; raises if given
        # @yieldparam relation [ActiveRecord::Relation] run on the component
        # @yieldreturn [Object] the reader's value
        # @return [void]
        def reactive_query(name, scope, shared: nil, &transform)
          raise ArgumentError, "Query for :#{name} must be a proc" unless scope.is_a?(Proc)
          raise ArgumentError, 'reactive_query has no shared: option' unless shared.nil?

          self.reactive_queries = reactive_queries.merge(name => [scope, transform]).freeze

          define_method(name) { reactive_query_result(name) }
        end
      end

      # @param names [Array<Symbol>] reactive_query names; all of them when empty
      # @return [void]
      def refresh(*names)
        raise LiveCable::Error, 'refresh cannot be called during a render' if reactive_query_results

        names = self.class.reactive_queries.keys if names.empty?
        names.each { |name| reactive_query_definition(name) }
        return unless live_connection

        names.each do |name|
          fingerprint = Fingerprint.for(reactive_query_relation(name))
          next if fingerprint == stored_fingerprint(name)

          live_connection.store(live_id, name, fingerprint)
          dirty(name)
        end
      end

      # @param args [Array] arguments for LiveCable::Component::Rendering#render_in
      # @return [LiveCable::Rendering::RenderResult, ActiveSupport::SafeBuffer, String, nil]
      def render_in(...)
        self.reactive_query_results = {}
        check_reactive_query_digests if live_connection

        super
      ensure
        self.reactive_query_results = nil
      end

      private

      # @return [Hash{Symbol => Object}, nil] the reactive_query values read
      #   during the current render
      attr_accessor :reactive_query_results

      # @param name [Symbol]
      # @return [Array(Proc, Proc), Array(Proc, nil)] the scope and the transform
      def reactive_query_definition(name)
        self.class.reactive_queries.fetch(name) do
          raise LiveCable::Error, "Invalid reactive query: #{name}"
        end
      end

      # @param name [Symbol]
      # @return [ActiveRecord::Relation]
      def reactive_query_relation(name)
        relation = instance_exec(&reactive_query_definition(name).first)
        unless relation.is_a?(ActiveRecord::Relation)
          raise LiveCable::Error, "reactive_query :#{name} must return an ActiveRecord::Relation, got #{relation.class}"
        end
        unless relation.klass.column_names.include?('updated_at')
          raise LiveCable::Error, "reactive_query :#{name} needs an updated_at column on #{relation.klass.table_name}"
        end

        relation = relation.scope if relation.is_a?(ActiveRecord::Associations::CollectionProxy)
        relation.loaded? ? relation.dup : relation
      end

      # @param name [Symbol]
      # @return [Object] the relation, loaded, or the transform's value
      def reactive_query_result(name)
        results = reactive_query_results
        return results[name] if results&.key?(name)

        transform = reactive_query_definition(name).last
        relation = reactive_query_relation(name)
        early = Fingerprint.for(relation.dup) if results && live_connection && fingerprint_first?(name, relation)
        result = transform ? instance_exec(relation, &transform) : relation.load
        return result unless results

        if live_connection
          self.class.unloaded_reactive_queries[name] = !relation.loaded?
          fingerprint = fingerprinted_from_records?(relation) ? Fingerprint.for(relation) : early
          live_connection.store(live_id, name, fingerprint || Fingerprint.for(relation.dup))
        end

        results[name] = result
      end

      # Taken before the block when it won't come from the loaded records, so a
      # row committed while the block runs is in neither, and its refresh sees it
      #
      # @param name [Symbol]
      # @param relation [ActiveRecord::Relation] not yet loaded
      # @return [Boolean]
      def fingerprint_first?(name, relation)
        relation.eager_loading? || relation.select_values.any? || relation.distinct_value ||
          Fingerprint.windowed?(relation) || self.class.unloaded_reactive_queries.fetch(name, false)
      end

      # Rails counts a loaded relation's records, which only matches its SQL
      # COUNT(*) when each row is one record with its own updated_at.
      #
      # @param relation [ActiveRecord::Relation]
      # @return [Boolean]
      def fingerprinted_from_records?(relation)
        relation.loaded? && !relation.eager_loading? && relation.select_values.empty? &&
          !relation.distinct_value && !Fingerprint.windowed?(relation)
      end

      # @param name [Symbol]
      # @return [LiveCable::Component::ReactiveQueries::Fingerprint, nil]
      def stored_fingerprint(name)
        live_connection.get(live_id, self, name, nil)
      end

      # @return [void]
      def check_reactive_query_digests
        return if self.class.reactive_queries.empty? || live_connection.changeset_for(self).empty?

        self.class.reactive_queries.each_key do |name|
          stored = stored_fingerprint(name)
          next if stored.nil? || stored.digest == Fingerprint.digest(reactive_query_relation(name))

          dirty(name)
        end
      end
    end
  end
end
