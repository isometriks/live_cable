# frozen_string_literal: true

module LiveCable
  class Configuration
    # When true, error broadcasts include the full backtrace.
    # Defaults to true outside of production so developers see stack traces,
    # and false in production to avoid leaking internals to the client.
    # Override in an initializer:
    #
    #   LiveCable.configure do |config|
    #     config.verbose_errors = false
    #   end
    attr_accessor :verbose_errors

    # When true, collection streams check what can only be seen at render
    # time: that a row whose element sets its own id renders its key there,
    # and that a component's template renders every stream it declares.
    # Defaults to true outside of production.
    attr_accessor :verify_stream_items

    # When true, a template logs a warning, once per loop, for a loop whose
    # rows have no key and render form fields, or render more than
    # UnkeyedLoop::MANY_ROWS rows. Read when a template compiles: with it
    # off, the compiled template does no checking. Defaults to true in
    # development only.
    # @return [Boolean]
    attr_accessor :warn_unkeyed_loops

    def initialize
      @verbose_errors = !Rails.env.production?
      @verify_stream_items = !Rails.env.production?
      @warn_unkeyed_loops = Rails.env.development?
    end
  end

  class << self
    def configuration
      @configuration ||= Configuration.new
    end

    def configure
      yield configuration
    end
  end
end
