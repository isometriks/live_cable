# frozen_string_literal: true

require 'prism'

module LiveCable
  module Rendering
    # A structured loop without row keys, while its template compiles with
    # Configuration#warn_unkeyed_loops on. The compiler notes the form fields
    # its rows render; a loop with fields warns when its block compiles to a
    # tree, and one without has its tree check how many rows each render
    # gives it.
    class UnkeyedLoop
      # Up to a page of rows, resending the rows after a change costs little
      MANY_ROWS = 50
      FIELD_TAGS = %w[input select textarea].to_set.freeze
      FIELD_HELPERS = %i[
        check_box check_box_tag radio_button radio_button_tag select select_tag text_area text_area_tag
        textarea collection_select grouped_collection_select time_zone_select date_select datetime_select
        time_select rich_text_area rich_textarea
      ].to_set.freeze
      STATELESS_HELPERS = %i[hidden_field hidden_field_tag].to_set.freeze

      # @param location [String] The loop's file and line
      # @param variable [Symbol, nil] The loop's first variable, which the fix names
      # @return [void]
      def self.warn_many_rows(location, variable)
        LiveCable.warn_once(message(location, variable,
          "this loop rendered more than #{MANY_ROWS} rows without a key, so the client matches them by " \
          'position: adding or removing a row resends every row after it, and the component is morphed ' \
          'instead of patched'))
      end

      # @param location [String]
      # @param variable [Symbol, nil]
      # @param problem [String]
      # @return [String]
      def self.message(location, variable, problem)
        variable ||= :item
        "[LiveCable] #{location}: #{problem}. Render each row as one element keyed by the loop's variables: " \
          "id=\"<%= dom_id(#{variable}) %>\" or live-key=\"<%= #{variable}.id %>\" " \
          '(config.warn_unkeyed_loops = false turns this off)'
      end

      # @param name [String] An HTML element's tag name
      # @return [Boolean]
      def self.field_tag?(name)
        FIELD_TAGS.include?(name.downcase)
      end

      # @param code [String] An output tag's Ruby
      # @return [Boolean] Whether it calls a form helper that renders a field
      def self.field_helper?(code)
        code.match?(/_field|_box|_button|select|text_?area/) && field_call?(Prism.parse(code).value)
      end

      # @param node [Prism::Node]
      # @return [Boolean]
      def self.field_call?(node)
        if node.is_a?(Prism::CallNode) && !STATELESS_HELPERS.include?(node.name) &&
           (FIELD_HELPERS.include?(node.name) || node.name.end_with?('_field', '_field_tag'))
          return true
        end

        node.compact_child_nodes.any? { |child| field_call?(child) }
      end
      private_class_method :field_call?

      # @return [String] The loop's file and line
      attr_reader :location

      # @return [Symbol, nil] The loop's first variable
      attr_reader :variable

      # @param location [String]
      # @param variable [Symbol, nil]
      def initialize(location, variable)
        @location = location
        @variable = variable
        @fields = false
      end

      # @return [void]
      def found_field
        self.fields = true
      end

      # @return [Boolean] Whether its rows render a form field
      def fields?
        fields
      end

      # @return [void]
      def warn_about_fields
        return unless fields?

        LiveCable.warn_once(self.class.message(location, variable,
          "this loop's rows render form fields but have no key, so the client matches them by position: " \
          'after a row is added or removed, what the user typed in one row can end up in another'))
      end

      # @param rows [String] The variable that holds the loop's rows
      # @return [String] Ruby that warns when a render gives the loop many rows
      def row_check(rows)
        "#{self.class.name}.warn_many_rows(#{location.inspect}, #{variable.inspect}) " \
          "if #{rows}.length > #{MANY_ROWS}\n"
      end

      private

      # @return [Boolean]
      attr_accessor :fields
    end
  end
end
