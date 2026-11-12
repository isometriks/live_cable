# frozen_string_literal: true

module LiveCable
  class Connection
    module Broadcasting
      extend ActiveSupport::Concern

      # @return [Array<LiveCable::Component>] Components that were broadcast to
      #   (rendered or errored), including children rendered by their parents
      def broadcast_changeset
        synchronize { broadcast_changeset_unsynchronized }
      end

      # Sends the render a component subscribes with.
      #
      # @param component [LiveCable::Component]
      # @return [Boolean] whether a frame went out; a render callback may halt it
      def broadcast_subscribe_render(component)
        synchronize do
          self.shipped_shared = nil
          shared = shared_changeset
          sent = component.broadcast_render(subscribed: true)

          rendered = Set.new.compare_by_identity
          add_tree(component, :rendered_children, rendered)
          settle_shared(shared, rendered)
          sent
        end
      end

      private

      def broadcast_changeset_unsynchronized
        rendered = Set.new.compare_by_identity
        self.shipped_shared = nil
        self.written_after_render = nil
        shared = shared_changeset
        changed = lambda do |component|
          containers[component.live_id].changed? || component.shared_reactive_variables.intersect?(shared)
        end

        list = components.values
        list = list.any?(&changed) ? parents_first(list) : []

        dropping do
          list.each do |component|
            # Component may have already been re-rendered by a parent, so don't render it again
            next if rendered.include?(component)
            # Taken off the connection by a refusal earlier in the cycle
            next unless components[component.live_id].equal?(component)
            next unless changed.call(component)

            # Still last cycle's: a render that a callback halts doesn't replace it
            component.rendered_children.clear

            begin
              component.broadcast_render
            rescue StandardError, ScriptError => error
              add_tree(component, :owned_children, rendered)
              handle_error(component, error)
            end

            # A frame with no channel to go out on carries nothing, so the children it rendered still need their own
            add_tree(component, :rendered_children, rendered) if component.live_channel?
          end
        end

        settle_shared(shared, rendered)

        # Deliver events from components that didn't broadcast a render this
        # cycle (no state change, or rendered inline by a parent) - rendered
        # components already flushed their events with the refresh, and the
        # component awaiting its reply sends them with its _ack.
        #
        # A component rendered inline by a parent has no channel of its own
        # yet, so it can't deliver anything. Leave its events queued (don't
        # flush) so they're delivered when its own subscription connects,
        # rather than silently dropped here.
        components.each_value do |component|
          next unless component.subscribed?
          next if awaiting_reply?(component)

          component.broadcast_events
        end

        rendered.to_a
      end

      # Parents come before the children they own, so a child its parent
      # renders inline is already handled when the loop reaches it.
      def parents_first(list)
        children = list.each_with_object({}.compare_by_identity) do |component, by_parent|
          by_parent[component] = component.owned_children
        end
        owned = Set.new.compare_by_identity.merge(children.values.flatten)
        ordered = {}.compare_by_identity
        visit = lambda do |component|
          next if ordered.key?(component) || !children.key?(component)

          ordered[component] = true
          children[component].each(&visit)
        end
        list.each { |component| visit.call(component) unless owned.include?(component) }

        ordered.keys.concat(list.reject { |component| ordered.key?(component) })
      end

      def add_tree(component, children, seen)
        return unless seen.add?(component)

        component.public_send(children).each { |child| add_tree(child, children, seen) }
      end
    end
  end
end
