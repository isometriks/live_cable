# frozen_string_literal: true

module LiveCable
  module Rendering
    # The elements Herb's Action View helper parsing finds in a template
    # (`tag.div do`, `content_tag`, `link_to`...), by where their tag starts.
    #
    # The template itself compiles from a parse without that option, because
    # Herb then also rewrites conditional output tags (`<%= 'a' if b %>`,
    # ternaries) into if nodes, which would change how every template
    # compiles. The compiler looks a block or output tag up here instead.
    class HelperIndex
      # @param source [String] The template's source
      # @return [HelperIndex]
      def self.parse(source)
        new(::Herb.parse(source, track_whitespace: true, action_view_helpers: true).value)
      end

      # @param document [Herb::AST::DocumentNode] Parsed with action_view_helpers
      def initialize(document)
        @elements = {}
        collect(document)
      end

      # @param node [Herb::AST::Node] An ERB tag from the template's own parse
      # @return [Herb::AST::HTMLElementNode, nil] The element a helper call in it writes
      def element_for(node)
        elements[key(node.location.start)]
      end

      private

      # @return [Hash{Array(Integer, Integer)=>Herb::AST::HTMLElementNode}]
      attr_reader :elements

      # @param node [Herb::AST::Node]
      # @return [void]
      def collect(node)
        if node.is_a?(Herb::AST::HTMLElementNode) && node.open_tag.is_a?(Herb::AST::ERBOpenTagNode)
          elements[key(node.open_tag.location.start)] = node
        end

        node.child_nodes.compact.each { |child| collect(child) }
      end

      # @param position [Herb::Position]
      # @return [Array(Integer, Integer)]
      def key(position)
        [position.line, position.column]
      end
    end
  end
end
