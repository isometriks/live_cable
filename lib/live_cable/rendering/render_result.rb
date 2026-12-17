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

      def as_json
        {
          TEMPLATE => template_hash,
          PARTS => parts,
          STATICS => statics.as_json,
          CHILDREN => child_results.reject { |_k, v| v.empty? }.as_json,
        }.compact_blank
      end
    end
  end
end
