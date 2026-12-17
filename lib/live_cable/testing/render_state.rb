# frozen_string_literal: true

module LiveCable
  module Testing
    # Reconstructs a component's rendered HTML from _refresh broadcasts,
    # mirroring what the JavaScript client does: the first refresh carries
    # all parts, subsequent refreshes carry only the changed parts (nil
    # means unchanged), and child components arrive as separate results
    # referenced by <LiveCable child-live-id="..."> placeholders. Results for
    # children at every depth arrive in the root's CHILDREN (c), so the whole
    # tree shares one set of child states.
    #
    # A control block's part is a node or a diff against the node already
    # held (see LiveCable::Rendering::Tree), rendered with the statics that
    # arrive in STATICS (s).
    class RenderState
      CHILD_PLACEHOLDER = %r{<LiveCable child-live-id="(?<live_id>[^"]+)"></LiveCable>}

      # @param registry [LiveCable::Testing::RenderStates] the states of the
      #   other components on the connection, which hold its children's
      def initialize(registry = RenderStates.new)
        @parts_by_template = {}
        @statics_by_template = Hash.new { |hash, key| hash[key] = {} }
        @last_template = nil
        @registry = registry
      end

      # @param refresh [Hash] A _refresh payload ({ h:, p:, c: })
      # @return [void]
      def apply(refresh)
        refresh = refresh.as_json # Normalize symbol/string keys

        template = refresh[Rendering::RenderResult::TEMPLATE.name] || @last_template || 'default'
        @last_template = template

        parts = refresh[Rendering::RenderResult::PARTS.name] || []
        statics_by_template[template].merge!(refresh[Rendering::RenderResult::STATICS.name] || {})

        if @parts_by_template.key?(template)
          stored = parts_by_template[template]

          parts.each_with_index do |part, index|
            stored[index] = Rendering::Tree.apply(stored[index], part) unless part.nil?
          end
        else
          @parts_by_template[template] = parts.dup
        end

        (refresh[Rendering::RenderResult::CHILDREN.name] || {}).each do |live_id, child_refresh|
          registry.state(live_id).apply(child_refresh)
        end
      end

      # Applies a refresh once a test reads what is rendered, after the frames sent before it
      #
      # @param refresh [Hash] A _refresh payload ({ h:, p:, c: })
      # @return [void]
      def queue(refresh)
        registry.queue(self, refresh)
      end

      # @param template_hash [String] The h of the template's renders
      # @param stream [LiveCable::Rendering::Streams::Stream]
      # @return [Array<String>] The keys of the stream's rows, in order, or
      #   none when it isn't shown
      def stream_keys(template_hash, stream)
        node = Rendering::Tree.node_at(parts_by_template[template_hash]&.[](stream.part), stream.path)
        node.is_a?(Hash) && node[Rendering::Tree::STREAM] == stream.name.to_s ? node[Rendering::Tree::KEYS] : []
      end

      # @return [String] The reconstructed HTML with child placeholders resolved
      def html
        parts = @parts_by_template[@last_template]
        return '' unless parts

        statics = statics_by_template[last_template]

        parts.map { |part| Rendering::Tree.render(part, statics) }.join.gsub(CHILD_PLACEHOLDER) do
          registry.state(CGI.unescapeHTML(Regexp.last_match[:live_id])).html
        end
      end

      private

      # @return [Hash{String => Array<String, Hash, nil>}] Each template's parts, by template hash
      attr_reader :parts_by_template

      # @return [Hash{String => Hash{String => Array<String>}}] Each template's statics, by template hash
      attr_reader :statics_by_template

      # @return [String, nil] The template hash of the last refresh
      attr_accessor :last_template

      # @return [LiveCable::Testing::RenderStates]
      attr_reader :registry
    end
  end
end
