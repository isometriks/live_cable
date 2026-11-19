# frozen_string_literal: true

module LiveCable
  class Component
    module Rendering
      extend ActiveSupport::Concern

      included do
        class_attribute :is_compound, default: false
      end

      class_methods do
        def compound
          self.is_compound = true
        end

        # @api private
        # @return [String] The template path, or the directory of a compound component's variants
        def partial_path_base
          @partial_path_base ||= name.underscore.freeze
        end
      end

      def render
        @rendered = true
        return render_in(live_connection.view_context(channel&.params&.[](:path))) if live_connection

        ApplicationController.renderer.render(self, layout: false)
      end

      # Rails 7.1's Template::Renderable calls renderable.format, where 7.2+ uses try(:format).
      def format(*args) = args.empty? ? nil : super

      # @return [String]
      def to_partial_path
        base = self.class.partial_path_base

        if self.class.is_compound
          state = variant
          raise LiveCable::Error, "#{self.class.name}#variant must return a non-nil value" if state.nil?

          "#{base}/#{state}"
        else
          base
        end
      end

      def variant
        'component'
      end

      def render_in(view_context)
        template_changed = false
        shipped = nil
        statics = {}

        view, render_context = view_context.with_render_context(self) do |context|
          # Taken here, after a new inline child's defaults are applied
          shipped = live_connection&.pending_changes(self)
          local_assigns = locals(view_context)
          result = view_context.render(template: to_partial_path, locals: local_assigns)

          unless result.is_a?(LiveCable::Rendering::Partial)
            if self.class.collection_streams.any?
              raise LiveCable::Error,
                "#{self.class.name} declares collection streams, which need a .live.erb template, but " \
                "#{to_partial_path} rendered another kind: rename it to #{to_partial_path}.html.live.erb"
            end

            LiveCable.warn_once(
              "[LiveCable] #{to_partial_path} was rendered without a .live.erb template; " \
              'the full template diff is sent on every change, which is less performant.'
            )
            live_connection.consume(self, shipped) if shipped

            next result
          end

          verify_streams_rendered(result)

          # Track which template we're rendering
          current_template_path = to_partial_path

          @previous_template_path ||= nil

          # Detect template change - if template changed, force dynamic render
          template_changed = !previous_template_path.nil? && previous_template_path != current_template_path

          # Determine if we should send diffs or full render
          changes = if static_sent[current_template_path]
                      # Static already sent for this template
                      template_changed || render_halted ? :dynamic : live_connection&.changeset_for(self)
                    else
                      :all
                    end

          @previous_template_path = current_template_path

          # A full render starts the client's copy of this template afresh
          tree_tracker.reset(current_template_path) if changes == :all
          self.previous_live_template = result

          renderer = result.for_component(self, view_context, local_assigns:, render_context: context)
          # After a halt the client still holds its streams' rows
          parts = renderer.render_changes(changes, refill_streams: changes == :all || template_changed)

          # The root attributes go into the first part's markup, so a
          # template that opens with a control block sends that part as HTML.
          parts[0] = render_tree_html(parts[0], result) if parts[0].is_a?(Hash)
          next parts.map { |part| part.is_a?(Hash) ? render_tree_html(part, result) : part } unless live_connection

          parts, statics = tree_tracker.process(current_template_path, parts, result.statics, result.streams.values)
          send_held_streams(renderer, result, parts, statics) if context.delivering?
          # Before an inline child's after_render, so what that writes stays pending
          live_connection.consume(self, shipped) if shipped

          parts
        end

        # A render callback halted this inline render: the client keeps the
        # child's last render, and its children stay owned but unrendered
        if view.nil? && live_connection && !render_context.root?
          render_context.inherit_skipped(previous_render_context) if previous_render_context
          @previous_render_context = render_context

          # Without a Partial the client stores nothing for the child to keep
          return plain_html ? insert_root_attributes(plain_html, view_context) : child_placeholder(view_context)
        end

        unless (partial = view.is_a?(Array))
          view = [view]
          @plain_html = view[0] if live_connection
        end

        # If we are rendering the initial page, we only need to add the attributes to most parent element
        # as it will re-render again anyway when the socket is available. On this render when the live connection
        # is available, the components can be stored properly, so when each of their sockets connects, it won't need
        # to render them again. This prevents multiple re-renders of children when the parent renders, then renders
        # again, and then the child socket connects and renders that again as well.
        if (render_context.root? || live_connection) && !view[0].nil?
          view[0] = insert_root_attributes(view[0], view_context)
        end

        if previous_render_context
          render_context.inherit_skipped(previous_render_context) unless template_changed
          owned = render_context.owned_children.to_set(&:object_id)
          dropped = previous_render_context.owned_children.reject { |child| owned.include?(child.object_id) }
          live_connection.drop(dropped)
        end

        # We didn't get a LiveCable Partial, so just return it with one part
        unless partial
          if live_connection && render_context.root?
            return LiveCable::Rendering::RenderResult.new(live_id, view, to_partial_path)
          else
            return view[0]
          end
        end

        if live_connection
          @plain_html = nil

          # A frame with no subscription to carry it is dropped, so the client never gets these parts
          if render_context.delivering?
            static_sent[previous_template_path] = true
            @render_halted = false
          end

          @previous_render_context = render_context
          result = LiveCable::Rendering::RenderResult.new(live_id, view, to_partial_path, statics:)

          if render_context.root?
            result.child_results = render_context.take_render_results

            return result
          else
            # Always use LiveCable placeholder for non-root children
            # This allows JavaScript to store the component before subscription connects
            render_context << result

            return child_placeholder(view_context)
          end
        end

        view_context.safe_join(view)
      end

      # @return [Array<LiveCable::Component>]
      def rendered_children
        previous_render_context&.children || []
      end

      # @return [Array<LiveCable::Component>]
      def owned_children
        previous_render_context&.owned_children || []
      end

      # @api private
      # Keeps the page's copy of a child its parent renders again, rather
      # than rendering it, when the render would send nothing.
      #
      # @param parent_context [LiveCable::RenderContext] the parent's
      # @return [Boolean] whether it was kept
      def keep_render(parent_context)
        return false unless render_unchanged?

        parent_context.add_component(self)
        rendered_children.clear
        true
      end

      private

      # @return [Hash<String, Boolean>] the templates the client holds a whole render of
      def static_sent
        @static_sent ||= {}
      end

      # @return [String, nil]
      attr_reader :previous_template_path

      # @return [LiveCable::RenderContext, nil]
      attr_reader :previous_render_context

      # @return [String, nil] the last connected render of a template without a Partial
      attr_reader :plain_html

      # @return [Boolean] whether a render callback halted a render since the
      #   last one sent, whose changes the next render must still send
      attr_reader :render_halted

      # @return [Boolean] whether the client holds a whole render of the same
      #   template that no callback halted since, and nothing changed for it,
      #   its held streams' ops included
      def render_unchanged?
        template_path = previous_template_path
        return false if template_path.nil? || render_halted || !static_sent[template_path]

        !render_pending? && to_partial_path == template_path
      end

      def halted_callback_hook(filter, name)
        @render_halted = true if name == :render
        super
      end

      # @return [LiveCable::Rendering::Partial, nil] The template the last live render ran
      attr_accessor :previous_live_template

      # @return [LiveCable::Rendering::TreeTracker]
      def tree_tracker
        @tree_tracker ||= LiveCable::Rendering::TreeTracker.new
      end

      # Ops and resets for streams the client holds, written into the parts
      # at each stream's path, whether or not its part ran
      #
      # @param renderer [LiveCable::Rendering::PartialRenderer]
      # @param template [LiveCable::Rendering::Partial]
      # @param parts [Array<String, Hash, nil>] The parts to send, after the tree tracker's diffs
      # @param statics [Hash{Integer=>Array<String>}] The statics to send with them
      # @return [void]
      def send_held_streams(renderer, template, parts, statics)
        held = renderer.render_held_streams do |stream|
          tree_tracker.held_stream?(previous_template_path, template.statics, stream)
        end

        held.each do |stream, update|
          parts[stream.part] = LiveCable::Rendering::Tree.merge_diff(
            parts[stream.part], LiveCable::Rendering::Tree.path_diff(stream.path, update)
          )
          statics.merge!(tree_tracker.statics_for(previous_template_path, update))
        end
      end

      # @param template [LiveCable::Rendering::Partial]
      # @raise [LiveCable::Error] when the template leaves out a stream the class declares
      # @return [void]
      def verify_streams_rendered(template)
        return if self.class.is_compound || !LiveCable.configuration.verify_stream_items

        missing = self.class.collection_streams.keys - template.streams.keys
        return if missing.empty?

        raise LiveCable::Error, "#{self.class.name} declares stream :#{missing.first}, but " \
                                "#{to_partial_path}.html.live.erb has no `live_stream_for :#{missing.first}`"
      end

      # @param node [Hash{String => Object}] A structured part
      # @param template [LiveCable::Rendering::Partial]
      # @return [ActiveSupport::SafeBuffer]
      def render_tree_html(node, template)
        LiveCable::Rendering::Tree.render(node, template.statics).html_safe
      end

      def insert_root_attributes(html, view_context)
        # Leading whitespace and comments (Rails' file annotations span lines), then the root's tag
        matches = html.match(/\A(?>\s+|<!--.*?-->)*<([a-zA-Z0-9-]+)/m) ||
                  html.match(/(?:\n\s*|^\s*|<!--.*?-->)<([a-zA-Z0-9-]+)/)

        unless matches
          preview = html.to_s.strip[0, 80]
          raise LiveCable::Error,
            "#{self.class.name} template must have a single root HTML element " \
            "(could not find an opening tag in the first part of rendered output: #{preview.inspect})"
        end

        attributes = {
          'live-id' => id,
          'live-component' => self.class.component_string,
          'live-actions' => self.class.allowed_actions.to_json,
          'data-live-status-value' => subscribed? ? 'subscribed' : 'disconnected',
        }

        # Sign the defaults so the client can't tamper with them on the round
        # trip and set non-writable reactive variables at subscribe time.
        unless live_connection
          attributes['live-defaults'] = LiveCable::DefaultsSigner.sign(defaults, self.class.component_string, id)
        end

        # Build a new string rather than mutating `html` in place with
        # String#insert - the rendered part may be frozen, which would raise
        # a FrozenError.
        insert_at = matches.end(1)
        rendered_attributes = " #{view_context.tag.attributes(attributes)}"
        "#{html[0...insert_at]}#{rendered_attributes}#{html[insert_at..]}".html_safe
      end

      def child_placeholder(view_context)
        view_context.content_tag('LiveCable', nil, 'child-live-id' => live_id)
      end

      def locals(view_context)
        identifiers = channel ? channel.connection.identifiers.to_a : []

        (all_reactive_variables | (self.class.shared_variables || []) | identifiers).
          to_h { |v| [v, view_context.live_cable_unwrap(public_send(v))] }.
          merge(
            component: self
          )
      end
    end
  end
end
