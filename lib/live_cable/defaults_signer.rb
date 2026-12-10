# frozen_string_literal: true

module LiveCable
  # Signs and verifies the reactive-variable defaults that travel from a
  # server-rendered page to the client and back on subscribe.
  #
  # Defaults originate on the server in the `live(...)` helper, but they are
  # emitted into the DOM as a `live-defaults` attribute and re-sent by the
  # client when its ActionCable subscription connects. Because that value
  # round-trips through the browser, it cannot be trusted: without signing, a
  # user could edit the attribute (or craft the subscribe frame) to set *any*
  # reactive variable at subscribe time - including ones deliberately not
  # marked `writable:`, such as a record id, price, or tenant key.
  #
  # The blob is signed with a key derived from secret_key_base for this purpose
  # alone and bound to the component's name and id, so a tampered or replayed
  # value verifies as invalid and is treated as no defaults at all. It carries
  # no purpose of its own: ActionCable repeats it in every frame's identifier.
  module DefaultsSigner
    PURPOSE = 'live_cable/defaults'
    JSON_SAFE = [String, Symbol, Numeric, TrueClass, FalseClass, NilClass, Date, Time].freeze

    # Plain JSON both ways: JSON.load builds whatever object a json_class key
    # names, and ActiveSupport::JSON can turn date-like strings into dates.
    module Serializer
      module_function

      # @param value [Object] JSON-native
      # @return [String]
      def dump(value) = JSON.generate(value)

      # @param string [String]
      # @return [Object]
      def load(string) = JSON.parse(string)
    end
    private_constant :Serializer

    module_function

    # Equal defaults always sign to the same blob, so the client can compare
    # blobs to tell whether a component's defaults have changed.
    #
    # @param defaults [Hash] The reactive-variable defaults to sign
    # @param component [String] The component's name, as in its live id
    # @param id [String] The component instance's id
    # @return [String] A signed, tamper-evident blob
    def sign(defaults, component, id)
      defaults = sort_keys((defaults || {}).as_json)

      verifier.generate([component, id.to_s, defaults])
    end

    # The defaults as the component gets them back from the page on
    # subscribe, so a prerender can render with the same values. In
    # development and test, warns about any default that changes on the way.
    #
    # @param defaults [Hash]
    # @param component_class [Class] Named in warnings and errors
    # @return [Hash] String-keyed, JSON-native defaults
    # @raise [ArgumentError] if a default is or holds anything but strings,
    #   symbols, numbers, booleans, nil, times, dates and permitted params,
    #   whose JSON form could put a record's attributes or an object's state
    #   in the page
    def round_trip(defaults, component_class)
      defaults ||= {}
      reject_unsafe(defaults, component_class)
      json = sort_keys(JSON.parse(JSON.generate(defaults.as_json)))

      warn_about_changed(defaults, json, component_class) if Rails.env.local?

      json
    end

    # @param json [Object] JSON-native
    # @return [Object] the same, with every hash's keys in order
    def sort_keys(json)
      case json
      when Hash then json.sort_by(&:first).to_h { |key, value| [key, sort_keys(value)] }
      when Array then json.map { |item| sort_keys(item) }
      else json
      end
    end

    # @param blob [String, nil] A blob previously produced by {sign}
    # @param component [String] The component's name the blob must be bound to
    # @param id [String] The component instance's id the blob must be bound to
    # @return [Hash] The verified defaults, or an empty hash when the blob is
    #   blank, not a string, tampered with, or bound to a different component
    def verify(blob, component, id)
      return {} unless blob.is_a?(String) && blob.present?

      data = verifier.verified(blob)
      return data[2] if data.is_a?(Array) && data[0] == component && data[1] == id.to_s && data[2].is_a?(Hash)

      legacy_defaults(blob, component, id.to_s)
    end

    # A 0.5 blob is a hash under a purpose, bound to "component/id" joined,
    # which counter + deep/1 and counter/deep + 1 share; drop it in a later release
    #
    # @param blob [String]
    # @param component [String]
    # @param id [String]
    # @return [Hash]
    def legacy_defaults(blob, component, id)
      data = verifier.verified(blob, purpose: PURPOSE)
      return {} unless data.is_a?(Hash) && data['live_id'] == "#{component}/#{id}"
      return {} unless one_component_reading?(data['live_id'])

      data['defaults'] || {}
    end

    # @param live_id [String]
    # @return [Boolean]
    def one_component_reading?(live_id)
      parts = live_id.split('/', -1)

      (1...parts.length).one? do |index|
        name = parts.take(index)
        name.none?(&:empty?) && LiveCable.component_class(name.join('/'))
      end
    end

    def reject_unsafe(defaults, component_class)
      defaults.each do |key, value|
        value = undelegated(value)
        unsafe = unsafe_part(value) or next

        raise ArgumentError, "#{component_class.name} default :#{key} (#{value.class}) #{unsafe_reason(unsafe)}"
      end
    end

    def unsafe_reason(unsafe)
      if record?(unsafe)
        'is or holds an ActiveRecord record, which would be signed into the page as JSON with every one of its ' \
          'attributes. Pass its id and load the record in the component.'
      elsif params?(unsafe)
        "is or holds ActionController::Parameters that aren't permitted. Permit the keys it may take, " \
          'such as params.permit(:status).'
      else
        "is or holds an object (#{unsafe.class}) that isn't JSON-native, which would be signed into the page as " \
          'its JSON form, often every one of its instance variables. Pass strings, numbers, booleans, nil, times, ' \
          'or arrays and hashes of those, and load anything else in the component.'
      end
    end

    # The first thing in value that JSON can't carry as itself, or nil.
    # is_a? rather than case, which TimeWithZone and Duration don't answer.
    def unsafe_part(value)
      value = undelegated(value)

      if JSON_SAFE.any? { |type| value.is_a?(type) }
        nil
      elsif params?(value)
        value.permitted? ? unsafe_part(value.to_h) : value
      elsif value.is_a?(Hash)
        value.each_value.lazy.filter_map { |item| unsafe_part(item) }.first
      elsif value.is_a?(Array)
        value.lazy.filter_map { |item| unsafe_part(item) }.first
      else
        value
      end
    end

    def params?(value)
      defined?(ActionController::Parameters) && value.is_a?(ActionController::Parameters)
    end

    def record?(value)
      defined?(ActiveRecord) && (value.is_a?(ActiveRecord::Base) || value.is_a?(ActiveRecord::Relation))
    end

    def undelegated(value)
      value = value.__getobj__ while value.is_a?(::Delegator)
      value
    end

    def warn_about_changed(defaults, json, component_class)
      defaults.each do |key, value|
        next if json[key.to_s] == value

        LiveCable.warn_once(
          "[LiveCable] #{component_class.name} default :#{key} (#{value.class}) is not JSON-native, so it " \
          'reaches the component as its JSON form. Pass strings, numbers, booleans, nil, or arrays and ' \
          'string-keyed hashes of those.'
        )
      end
    end

    # @return [ActiveSupport::MessageVerifier]
    def verifier
      ActiveSupport::MessageVerifier.new(secret, serializer: Serializer, url_safe: true)
    end

    # A key derived for this purpose alone, as Rails' own verifiers do, rather
    # than secret_key_base itself - which would make these signatures
    # interchangeable with anything else HMAC'd under the raw secret.
    def secret
      if Rails.application&.secret_key_base.blank?
        raise LiveCable::Error, 'secret_key_base is required to sign LiveCable defaults'
      end

      Rails.application.key_generator.generate_key(PURPOSE)
    end
  end
end
