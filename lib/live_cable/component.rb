# frozen_string_literal: true

module LiveCable
  class Component
    include ActiveSupport::Rescuable
    include ReactiveVariables
    include Identification
    include Lifecycle
    include Dispatching
    include Broadcasting
    include Events
    include Rendering
    include ReactiveQueries
    include Streaming
    include CollectionStreams
    include MethodDependencyTracking

    attr_accessor :live_connection

    # @return [String]
    attr_reader :id

    # @return [Hash]
    attr_reader :defaults

    def initialize(id, **defaults)
      @id = self.class.resolve_id(id)
      @rendered = false
      @subscribed = false
      @defaults = defaults
    end

    private

    # @return [Boolean]
    attr_reader :rendered

    # @return [Boolean]
    attr_accessor :subscribed

    # @return [LiveCable::Channel, nil]
    attr_accessor :channel
  end
end
