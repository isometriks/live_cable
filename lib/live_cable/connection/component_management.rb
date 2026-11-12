# frozen_string_literal: true

module LiveCable
  class Connection
    module ComponentManagement
      extend ActiveSupport::Concern

      def get_component(id)
        components[id]
      end

      # @param component [LiveCable::Component]
      # @param placed_by [LiveCable::Component, nil] the parent whose render placed it
      def add_component(component, placed_by: nil)
        synchronize do
          component.live_connection = self
          components[component.live_id] = component
          abandoned.delete(component.live_id)
          (@placed[component] ||= []) << placed_by if @placed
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

      # Destroys the children a render no longer places. During a render cycle
      # that waits for its end, as another parent may place them again.
      #
      # @param children [Array<LiveCable::Component>]
      def drop(children)
        @dropped ? @dropped.merge(children) : release(children, destroy: true)
      end

      # Disconnects a component the client let go of, with the children it
      # renders, which the client lets go of with it
      #
      # @param component [LiveCable::Component]
      def disconnect_component(component)
        return unless components[component.live_id].equal?(component)

        children = component.owned_children

        begin
          component.disconnect
        ensure
          release(children)
        end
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

      def dropping
        return yield if @dropped

        begin
          @dropped = Set.new.compare_by_identity
          @placed = {}.compare_by_identity
          yield
          release(@dropped, destroy: true)
        ensure
          @dropped = @placed = nil
        end
      end

      # Takes them, with their children, off the connection, so rendering
      # their live ids again builds new components
      def release(children, destroy: false)
        children.each do |child|
          next if still_placed?(child) || !components[child.live_id].equal?(child)

          grandchildren = child.owned_children

          begin
            child.broadcast_destroy if destroy
            leave(child)
          rescue StandardError, ScriptError => error
            # Reported, not raised: whatever let the child go did nothing wrong
            Rails.error.report(error)
          end

          release(grandchildren, destroy:)
        end
      end

      # A dropped child that rendered before it was destroyed placed its own children again
      def still_placed?(child)
        @placed&.[](child)&.any? { |parent| parent.nil? || components[parent.live_id].equal?(parent) }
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
