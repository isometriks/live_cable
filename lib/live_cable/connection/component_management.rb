# frozen_string_literal: true

module LiveCable
  class Connection
    module ComponentManagement
      extend ActiveSupport::Concern

      def get_component(id)
        components[id]
      end

      # @param component [LiveCable::Component]
      # @param placer [LiveCable::Component, nil] the parent whose render placed it
      # @return [void]
      def add_component(component, placer: nil)
        synchronize do
          component.live_connection = self
          components[component.live_id] = component
          abandoned.delete(component.live_id)
          refused.delete(component.live_id)
          (placers[component] ||= []) << placer if placers
        end
      end

      # Whether a parent dropped this child before it subscribed, so its
      # controller's late subscribe has nothing to build it from. Forgets it:
      # the client unsubscribes once that subscribe is answered.
      #
      # @param live_id [String]
      # @return [Boolean]
      def claim_abandoned(live_id)
        !abandoned.delete?(live_id).nil?
      end

      # @param live_id [String]
      # @return [LiveCable::Component, nil] the refused component a parent's
      #   render keeps in place of building it again
      def refused_component(live_id)
        refused[live_id]
      end

      # @param component [LiveCable::Component] from #refused_component
      # @param placer [LiveCable::Component]
      # @return [void]
      def keep_refused(component, placer:)
        (placers[component] ||= []) << placer if placers
      end

      # Destroys the children a render no longer places. During a render cycle
      # that waits for its end, as another parent may place them again.
      #
      # @param children [Array<LiveCable::Component>]
      def drop(children)
        dropped_children ? dropped_children.merge(children) : release(children, destroy: true)
      end

      # Disconnects a component the client let go of, with the children it
      # renders, which the client lets go of with it
      #
      # @param component [LiveCable::Component]
      # @return [void]
      def disconnect_component(component)
        return unless components[component.live_id].equal?(component)

        children = component.owned_children | placed_by(component)

        begin
          leave(component)
        ensure
          release(children)
        end
      end

      # Takes a refused component off the connection, but keeps it for the
      # parent that owns it, so the parent's renders don't build it again
      #
      # @param component [LiveCable::Component]
      # @return [void]
      def refuse_component(component)
        return unless components[component.live_id].equal?(component)

        refused[component.live_id] = component
        disconnect_component(component)
      rescue StandardError, ScriptError => error
        # Reported, not raised: the refusal already answers the message
        LiveCable.report_error(error, component:)
      end

      def remove_component(component)
        synchronize do
          next unless components[component.live_id].equal?(component)

          # Clean up the container to break observer reference chains
          container = containers.delete(component.live_id)
          container&.cleanup

          components.delete(component.live_id)

          # Clean up shared container if no components remain
          cleanup_shared_container
        end
      end

      private

      # @return [Set<LiveCable::Component>, nil] children dropped during a
      #   dropping block, released at its end
      attr_accessor :dropped_children

      # @return [Hash{LiveCable::Component => Array<LiveCable::Component, nil>}, nil]
      #   the parents that placed each component during a dropping block
      attr_accessor :placers

      def dropping
        return yield if dropped_children

        begin
          self.dropped_children = Set.new.compare_by_identity
          self.placers = {}.compare_by_identity
          yield
          release(dropped_children, destroy: true)
        ensure
          self.dropped_children = self.placers = nil
        end
      end

      # Takes them, with their children, off the connection, so rendering
      # their live ids again builds new components
      #
      # @param children [Enumerable<LiveCable::Component>]
      # @param destroy [Boolean] whether to tell each client to destroy it
      # @return [void]
      def release(children, destroy: false)
        children.each do |child|
          next if placed?(child)
          next forget_refused(child) unless components[child.live_id].equal?(child)

          grandchildren = child.owned_children

          begin
            child.broadcast_destroy if destroy
            leave(child)
          rescue StandardError, ScriptError => error
            # Reported, not raised: whatever let the child go did nothing wrong
            LiveCable.report_error(error, component: child)
          end

          release(grandchildren, destroy:)
        end
      end

      # Placed this cycle by a parent still on the connection, or by none. A
      # dropped child that rendered before it was destroyed placed its own children again.
      #
      # @param child [LiveCable::Component]
      # @return [Boolean]
      def placed?(child)
        (placers&.[](child) || []).any? { |placer| placer.nil? || components[placer.live_id].equal?(placer) }
      end

      # @param component [LiveCable::Component]
      # @return [Array<LiveCable::Component>] the children it placed during a dropping block
      def placed_by(component)
        placers ? placers.filter_map { |child, by| child if by.any? { it.equal?(component) } } : []
      end

      # @param component [LiveCable::Component]
      # @return [void]
      def forget_refused(component)
        refused.delete(component.live_id) if refused[component.live_id].equal?(component)
      end

      # @return [Hash<String, LiveCable::Component>]
      def refused
        @refused ||= {}
      end

      # One that never subscribed runs no disconnect callbacks
      def leave(component)
        return component.disconnect if component.live_channel?

        remove_component(component)
        component.live_connection = nil
        abandoned << component.live_id
      end

      # @return [Set<String>] live ids of children dropped before they subscribed, until built again
      def abandoned
        @abandoned ||= Set.new
      end

      def cleanup_shared_container
        return if components.any?

        shared = containers.delete(Connection::SHARED_CONTAINER)
        shared&.cleanup
      end
    end
  end
end
