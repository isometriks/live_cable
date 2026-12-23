# frozen_string_literal: true

module LiveCable
  module Rendering
    class RenderResult
      TEMPLATE_HASHES = Concurrent::Map.new
      private_constant :TEMPLATE_HASHES

      # Keys of a _refresh frame
      TEMPLATE = :h
      PARTS = :p
      STATICS = :s
      CHILDREN = :c

      # @return [String]
      attr_reader :live_id

      # @return [Array<String, nil>]
      attr_reader :parts

      # @return [String]
      attr_reader :template_hash

      # @return [Hash<String, RenderResult>]
      attr_accessor :child_results

      # @return [Hash{Integer=>Array<String>}] Statics of tree scopes the client has not seen
      attr_reader :statics

      # @param template_path [String]
      # @return [String] What a render of the template sends as TEMPLATE
      def self.template_hash(template_path)
        TEMPLATE_HASHES.compute_if_absent(template_path) do
          Digest::SHA256.hexdigest(template_path)[0..11].freeze
        end
      end

      # @param live_id [String]
      # @param parts [Array<String, Hash, nil>] Rendered parts; nil is unchanged
      # @param template_path [String]
      # @param statics [Hash{Integer=>Array<String>}] Statics of tree scopes the client has not seen
      def initialize(live_id, parts, template_path, statics: {})
        @live_id = live_id
        @parts = parts
        @template_hash = self.class.template_hash(template_path)
        @child_results = {}
        @statics = statics
      end

      def empty?
        parts.compact.empty?
      end

      # Nothing re-rendered here or in any child
      def blank?
        empty? && child_results.values.all?(&:blank?)
      end

      # @param sparse [Boolean] Whether unchanged parts are left out and the
      #   rest keyed by index, rather than padded with nil
      # @return [Hash]
      def as_json(sparse: false)
        {
          TEMPLATE => template_hash,
          PARTS => sparse && parts.include?(nil) ? changed_parts : parts,
          STATICS => statics.as_json,
          CHILDREN => child_results.reject { |_k, v| v.empty? }.transform_values { |child| child.as_json(sparse:) },
        }.compact_blank
      end

      private

      # @return [Hash{String=>String, Hash}]
      def changed_parts
        parts.each_with_index.filter_map { |part, index| [index.to_s, part] unless part.nil? }.to_h
      end
    end
  end
end
