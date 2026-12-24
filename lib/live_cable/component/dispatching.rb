# frozen_string_literal: true

module LiveCable
  class Component
    module Dispatching
      extend ActiveSupport::Concern

      included do
        define_model_callbacks :dispatch, only: :before
        define_callbacks :reactive
      end

      class_methods do
        # Runs after a live-reactive field writes a variable: a client's write,
        # never the component's own, so a callback may set any variable.
        #
        # @param callbacks [Array<Symbol, Proc>]
        # @param only [Symbol, Array<Symbol>, nil] The variables to run for; nil for all
        # @param options [Hash] if: and unless:, as other callbacks take
        # @yield instead of a method name
        # @return [void]
        def after_reactive(*callbacks, only: nil, **options, &)
          if only
            names = Array(only).map(&:to_sym)
            options[:if] = [*options[:if], -> { names.include?(current_dispatch.name) }]
          end

          # prepend: after callbacks run last first
          set_callback(:reactive, :after, *callbacks, options.merge(prepend: true), &)
        end
      end

      # @return [LiveCable::Dispatch, nil] The client message being dispatched
      attr_reader :current_dispatch

      # Run the before_dispatch callbacks, then the action or reactive write
      # the message asks for, unless a callback threw :abort. A write's
      # after_reactive callbacks follow it.
      #
      # @param dispatch [LiveCable::Dispatch] Already checked against the
      #   component's actions and writable variables
      def perform_dispatch(dispatch)
        @current_dispatch = dispatch

        run_callbacks :dispatch do
          if dispatch.reactive?
            run_callbacks(:reactive) { public_send("#{dispatch.name}=", dispatch.value) }
          else
            # A reactive variable named method replaces Kernel#method
            action = Kernel.instance_method(:method).bind_call(self, dispatch.name)
            takes_params?(action) ? action.call(dispatch.params) : action.call
          end
        end
      ensure
        @current_dispatch = nil
      end

      private

      # A splat over another method is a forwarder (a (*) wrapper, an RSpec
      # stub), and so is an anonymous one (delegate, method_missing): it takes
      # what the method it wraps takes, if any. A method every component
      # inherits, such as Kernel#select or #loop, is no method it wraps.
      #
      # @param action [Method]
      # @return [Boolean]
      def takes_params?(action)
        action.parameters.any? do |type, name|
          case [type, name]
          in [:rest, _] if wraps?(action) then takes_params?(action.super_method)
          in [:req | :opt, _] then true
          in [:rest, _] then !name.nil? && name != :*
          else false
          end
        end
      end

      # @param action [Method]
      # @return [Boolean]
      def wraps?(action)
        wrapped = action.super_method
        !wrapped.nil? && !LiveCable::Component.ancestors.include?(wrapped.owner)
      end
    end
  end
end
