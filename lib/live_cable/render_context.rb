# frozen_string_literal: true

module LiveCable
  class RenderContext
    def initialize(component, root: nil)
      @component = component
      @children = []
      @root = root
      @render_results = {}
      @children_by_part = {}
      @current_part = nil
      @inline_renders = 0
    end

    # @return [Array<LiveCable::Component>]
    attr_reader :children

    # @return [LiveCable::Component]
    attr_reader :component

    # @return [Hash<String, RenderResult>]
    attr_reader :render_results

    # @return [Hash<Integer, Array<LiveCable::Component>>]
    attr_reader :children_by_part

    # @return [Integer] components rendered inline so far, with or without a connection
    attr_reader :inline_renders

    # @return [Symbol, nil] the collection stream whose row is rendering
    attr_accessor :rendering_stream_row

    def render_part(index)
      @current_part = index
      result = yield
      @children_by_part[index] ||= [] unless result.nil?
      result
    end

    # Carried children stay out of #children, which broadcast_changeset reads as
    # "rendered this cycle": a child there gets no render of its own that cycle.
    #
    # @param previous [RenderContext]
    def inherit_skipped(previous)
      @children_by_part.reverse_merge!(previous.children_by_part)
    end

    # @return [Array<LiveCable::Component>]
    def owned_children
      children_by_part.values.flatten.uniq(&:object_id)
    end

    def root?
      root.nil?
    end

    # @return [LiveCable::Component] the component whose frame carries this render
    def root_component
      root? ? component : root.component
    end

    # @return [Boolean] whether this render reaches the client
    def delivering?
      !live_connection.nil? && root_component.subscribed?
    end

    # The finished context is kept until the next render, which mustn't
    # keep the children's rendered rows with it.
    #
    # @return [Hash<String, RenderResult>]
    def take_render_results
      results = render_results
      self.render_results = {}
      results
    end

    def clear
      @children = nil
      @component = nil
    end

    # @param result [RenderResult]
    def <<(result)
      if root?
        render_results[result.live_id] = result
      else
        root << result
      end
    end

    def add_component(child)
      check_not_in_stream_row(child.live_id)
      @inline_renders += 1
      return unless live_connection

      live_connection.add_component(child, placer: component)
      children << child
      (@children_by_part[@current_part] ||= []) << child
    end

    # A child refused on this connection stays as the client last showed it.
    #
    # @param live_id [String]
    # @return [Boolean] whether the child was refused, and kept
    def keep_refused(live_id)
      child = live_connection&.refused_component(live_id)
      return false unless child

      self.inline_renders += 1
      live_connection.keep_refused(child, placer: component)
      (children_by_part[current_part] ||= []) << child
      true
    end

    # Rows render on their own when ops arrive, so nothing could own a
    # component rendered in one.
    #
    # @param live_id [String] The live component's
    # @raise [LiveCable::Error] while a stream's row renders
    # @return [void]
    def check_not_in_stream_row(live_id)
      return unless rendering_stream_row

      raise LiveCable::Error, "#{component.class.name} rendered the live component #{live_id} in a row of stream " \
                              ":#{rendering_stream_row}. Rows render on their own when ops arrive, so they can't " \
                              'hold live components: render it outside the stream'
    end

    # @return [LiveCable::Component, nil]
    def get_component(live_id)
      live_connection&.get_component(live_id)
    end

    # @return [LiveCable::Connection]
    def live_connection
      component.live_connection
    end

    # @param delegator [LiveCable::Delegator]
    # @return [Object] the value the template sees
    def unwrap(delegator)
      value = delegator.__getobj__
      locations = (tracked_values[value] ||= [])

      # `todos.first` builds a new wrapper on every call; one per set of observers is enough
      unless locations.any? { |root, _path| root.same_live_cable_observers?(delegator) }
        locations << [delegator, []]
        unindexed << delegator
      end

      value
    end

    # @param value [Array, Hash] a plain collection a component method returned
    # @return [Array, Hash] the collection with no Delegator left in it
    def unwrap_nested(value)
      unwrapped_nested[value] ||= Delegator.unwrap(value) { |delegator| unwrap(delegator) }
    end

    # Maps a prop back to tracked values, so a child's changes still mark this
    # component's variables, even through a collection built in the template.
    def track(value)
      return value unless trackable?(value)

      while (delegator = unindexed.shift)
        index_nested(delegator, delegator.__getobj__, [])
      end

      locations = tracked_values[value]

      # A child given a variable's own value shares its wrapper, so changes on either side re-render both
      stored, *aliases = stored_wrappers[value]
      if stored
        (aliases + locations.to_a.map(&:first)).each { |source| source.share_live_cable_observers_with(stored) }
        return stored
      end

      if locations&.one?
        delegator, path = locations.first
        return path.reduce(delegator) { |nested, key| nested[key] }
      end

      sources = locations ? locations.map(&:first) : sources_within(value).keys
      return value if sources.empty?

      tracked = value.is_a?(ModelObserver) ? value : Delegator.new(value)
      sources.each { |source| source.share_live_cable_observers_with(tracked) }
      tracked
    end

    # Siblings given the same collection share its walk, so this is memoized
    # for the whole render: nothing may change a prop while the parent renders.
    #
    # @param value [Object] a prop
    # @return [Integer, nil] a digest of an Array or Hash and the records in it
    def prop_digest(value)
      value = value.__getobj__ while value.is_a?(Delegator)
      content_digest(value) if value.is_a?(::Array) || value.is_a?(::Hash)
    end

    # A finished context is kept until the next render; drop what it unwrapped.
    def forget_tracked_values
      self.tracked_values = self.unindexed = self.unwrapped_nested = self.stored_wrappers = self.content_digests = nil
    end

    private

    # @return [LiveCable::RenderContext, nil]
    attr_reader :root

    # @return [Integer, nil] the part being rendered
    attr_accessor :current_part

    # @return [Integer]
    attr_writer :inline_renders

    # @return [Hash<String, RenderResult>]
    attr_writer :render_results

    # @return [Hash{Object => Array<Array(LiveCable::Delegator, Array)>}, nil]
    attr_writer :tracked_values

    # @return [Array<LiveCable::Delegator>, nil]
    attr_writer :unindexed

    # @return [Hash{Object => Object}, nil]
    attr_writer :unwrapped_nested

    # @return [Hash{Object => Array<LiveCable::Delegator>}, nil]
    attr_writer :stored_wrappers

    # @return [Hash{Array, Hash => Integer}, nil]
    attr_writer :content_digests

    # @param value [Object]
    # @return [Boolean]
    def trackable?(value)
      Delegator.supported?(value) || value.is_a?(ModelObserver)
    end

    # @return [Hash{Object => Array<Array(LiveCable::Delegator, Array)>}] by identity
    def tracked_values
      @tracked_values ||= {}.compare_by_identity
    end

    # @return [Array<LiveCable::Delegator>]
    def unindexed
      @unindexed ||= []
    end

    # @return [Hash{Object => Array<LiveCable::Delegator>}] by identity, each variable's value to its wrappers
    def stored_wrappers
      @stored_wrappers ||= begin
        variables = component.all_reactive_variables | component.shared_variables

        variables.each_with_object({}.compare_by_identity) do |variable, wrappers|
          value = component.public_send(variable)
          (wrappers[value.__getobj__] ||= []) << value if value.is_a?(Delegator)
        end
      end
    end

    # @return [Hash{Object => Object}] by identity
    def unwrapped_nested
      @unwrapped_nested ||= {}.compare_by_identity
    end

    def index_nested(delegator, value, path, seen = {}.compare_by_identity)
      nested_entries(value).each do |key, child|
        next if !trackable?(child) || seen.key?(child)

        seen[child] = true
        (tracked_values[child] ||= []) << [delegator, path + [key]]
        index_nested(delegator, child, path + [key], seen)
      end
    end

    # @return [Hash{LiveCable::Delegator => true}] by identity
    def sources_within(value, sources = {}.compare_by_identity, seen = {}.compare_by_identity)
      nested_entries(value).map(&:last).each do |child|
        next if !trackable?(child) || seen.key?(child)

        seen[child] = true
        locations = tracked_values[child]

        if locations
          locations.each { |location| sources[location.first] = true }
        else
          sources_within(child, sources, seen)
        end
      end

      sources
    end

    # @return [Hash{Array, Hash => Integer}] by identity
    def content_digests
      @content_digests ||= {}.compare_by_identity
    end

    # @param value [Object]
    # @return [Integer]
    def content_digest(value)
      case value
      when Delegator then content_digest(value.__getobj__)
      when ModelObserver then [value.class, value.id, value.live_cable_writes].hash
      when ::Array, ::Hash
        return content_digests[value] if content_digests.key?(value)

        content_digests[value] = 0
        content_digests[value] = collection_digest(value)
      else value.hash
      end
    end

    # @param value [Array, Hash]
    # @return [Integer]
    def collection_digest(value)
      if value.is_a?(::Hash)
        value.map { |key, child| [key, content_digest(child)] }.hash
      else
        value.map { |child| content_digest(child) }.hash
      end
    end

    def nested_entries(value)
      case value
      when Hash then value.each_pair
      when Array then value.each_with_index.map { |child, index| [index, child] }
      else []
      end
    end
  end
end
