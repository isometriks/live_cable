# frozen_string_literal: true

module LiveCable
  module Rendering
    # Remembers, per template, the tree nodes a component's client holds and
    # the statics it has been sent, so each render sends only what changed.
    #
    # A component lives as long as its connection, and its client keeps what
    # it was sent for as long as the component is on the page, so the two stay
    # in step the same way the static parts already do (see static_sent in
    # Component::Rendering).
    class TreeTracker
      State = Struct.new(:nodes, :sent_scopes, :statics)

      # @return [void]
      def initialize
        @states = {}
      end

      # Forgets what the client holds for a template, before a full render.
      #
      # @param template [String]
      # @return [void]
      def reset(template)
        states.delete(template)
      end

      # Replaces each tree node in the rendered parts with its diff against
      # the node last sent at that position, and collects the statics the
      # client has not seen.
      #
      # @param template [String] The template the parts were rendered from
      # @param parts [Array<String, Hash, nil>] Rendered parts; nil is unchanged
      # @param statics [Hash{Integer=>Array<String>}] The template's statics
      # @return [Array(Array, Hash)] The parts to send and the statics to send with them
      def process(template, parts, statics)
        state = states[template]

        # A recompiled template (edited in development) numbers its scopes
        # afresh, so what the client holds for the old one no longer applies.
        state = nil if state && state.statics != statics
        state ||= (states[template] = State.new({}, Set.new, statics))
        needed = {}

        sent = parts.each_with_index.map do |part, index|
          unless part.is_a?(Hash)
            state.nodes.delete(index) unless part.nil?
            next part
          end

          collect_statics(part, state, needed)

          previous = state.nodes[index]
          update = previous ? Tree.diff(previous, part) : part
          state.nodes[index] = held(previous, update)
          update
        end

        state.sent_scopes.merge(needed.keys)

        [sent, needed]
      end

      private

      # What the client holds once it applies the update: built from a copy of
      # what was sent, so the rendered values the app may still change in place
      # aren't shared with it
      #
      # @param previous [Hash{String => Object}, nil] The node held before
      # @param update [Hash{String => Object}, nil] What was sent for it
      # @return [Hash{String => Object}]
      def held(previous, update)
        return previous if update.nil?

        previous ? Tree.apply(previous, update.deep_dup) : update.deep_dup
      end

      # @return [Hash{String => State}] By template
      attr_reader :states

      # Adds the statics of the scopes the part uses that the client has not
      # been sent. A client that holds every scope of the template needs none.
      #
      # @param part [Hash{String => Object}] A tree node
      # @param state [State]
      # @param needed [Hash{Integer=>Array<String>}] Collects the statics to send
      # @return [void]
      def collect_statics(part, state, needed)
        return if state.sent_scopes.size == state.statics.size

        Tree.scope_ids(part).each do |scope|
          needed[scope] = state.statics.fetch(scope) unless state.sent_scopes.include?(scope)
        end
      end
    end
  end
end
