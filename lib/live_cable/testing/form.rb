# frozen_string_literal: true

module LiveCable
  module Testing
    # A live-form as a component rendered it, filled in and serialized the way
    # the browser sends it.
    class Form
      FIELDS = 'input, select, textarea, button'
      BUTTONS = %w[submit image button reset].freeze
      private_constant :FIELDS, :BUTTONS

      # @param html [String] the component's HTML
      # @param live_id [String] the component's, as in 'todo_list/today'
      # @param action [String]
      # @raise [LiveCable::Error] unless the component renders one form with the action
      # @return [LiveCable::Testing::Form]
      def self.find(html, live_id, action)
        document = Nokogiri::HTML5.fragment(html)
        forms = document.css('form[live-form]').select do |form|
          form['live-form'].split.any? { |call| call.split('->').last == action } &&
            owner_id(form) == live_id
        end
        return new(forms.first, document) if forms.one?

        raise LiveCable::Error, "Expected one form with live-form=\"#{action}\" in #{live_id}, found #{forms.size}"
      end

      # @param form [Nokogiri::XML::Element]
      # @return [String, nil] the live id of the component that rendered it
      def self.owner_id(form)
        root = form.key?('live-id') ? form : form.ancestors('[live-id]').first
        "#{root['live-component']}/#{root['live-id']}" if root
      end
      private_class_method :owner_id

      # @param element [Nokogiri::XML::Element]
      # @param document [Nokogiri::HTML5::DocumentFragment]
      def initialize(element, document)
        @element = element
        @document = document
      end

      # @param values [Hash] by field name, nested as params are
      # @return [void]
      def fill(values)
        flatten(values).each { |name, value| set(name, value) }
      end

      # @param button [String, nil] the submit button's label, or its name; nil for none
      # @return [String] the query string the browser would send
      def submit(button: nil)
        pressed = submit_button(button) if button
        pairs = fields.flat_map { |field| entries(field, pressed) }

        URI.encode_www_form(pairs + params)
      end

      private

      # @return [Nokogiri::XML::Element]
      attr_reader :element

      # @return [Nokogiri::HTML5::DocumentFragment]
      attr_reader :document

      # @return [Array<Nokogiri::XML::Element>] the form's enabled fields and buttons
      def fields
        document.css(FIELDS).select do |field|
          owner = field['form'] ? field['form'] == element['id'] : field.ancestors('form').first == element

          owner && !field.key?('disabled') && field.ancestors('fieldset[disabled]').empty?
        end
      end

      # @param values [Hash]
      # @param prefix [String, nil]
      # @return [Array<Array(String, Object)>] each field's name and value
      def flatten(values, prefix = nil)
        values.flat_map do |key, value|
          name = prefix ? "#{prefix}[#{key}]" : key.to_s
          value.is_a?(Hash) ? flatten(value, name) : [[name, value]]
        end
      end

      # @param name [String]
      # @param value [Object]
      # @raise [LiveCable::Error] unless a user could give the field the value
      # @return [void]
      def set(name, value)
        named = fields.select { |field| field['name'] == name && BUTTONS.exclude?(kind(field)) }
        named = fields.select { |field| field['name'] == "#{name}[]" } if named.empty? && value.is_a?(Array)
        raise LiveCable::Error, "The form has no field named #{name.inspect} to fill in" if named.empty?

        shown = named.reject { |field| kind(field) == 'hidden' }.presence || named
        case kind(shown.first)
        when 'checkbox', 'radio' then check(name, shown, value)
        when 'select' then choose(name, shown.first, value)
        else type(name, shown, value)
        end
      end

      # @param name [String]
      # @param boxes [Array<Nokogiri::XML::Element>]
      # @param value [Object] true or false for a lone checkbox, or the values to check
      # @return [void]
      def check(name, boxes, value)
        if [true, false].include?(value) && boxes.one?
          toggle(boxes.first, 'checked', value)
        else
          wanted = Array(value).map(&:to_s)
          offered!(name, wanted, boxes.map { |box| box['value'] || 'on' })
          boxes.each { |box| toggle(box, 'checked', wanted.include?(box['value'] || 'on')) }
        end
      end

      # @param name [String]
      # @param select [Nokogiri::XML::Element]
      # @param value [Object]
      # @return [void]
      def choose(name, select, value)
        options = select.css('option').reject { |option| disabled_option?(option) }
        wanted = Array(value).map(&:to_s)
        offered!(name, wanted, options.map { |option| option_value(option) })
        select.css('option').each { |option| toggle(option, 'selected', false) }
        options.each { |option| toggle(option, 'selected', true) if wanted.include?(option_value(option)) }
      end

      # @param name [String]
      # @param inputs [Array<Nokogiri::XML::Element>]
      # @param value [Object] an Array gives each field of the name its own
      # @return [void]
      def type(name, inputs, value)
        values = Array(value)
        unless values.size == inputs.size
          raise LiveCable::Error,
            "The form has #{inputs.size} fields named #{name.inspect}, given #{values.size} values"
        end

        inputs.zip(values) do |input, text|
          input.name == 'textarea' ? input.content = text.to_s : input['value'] = text.to_s
        end
      end

      # @param name [String]
      # @param wanted [Array<String>]
      # @param offered [Array<String>]
      # @raise [LiveCable::Error] when the field doesn't offer them all
      # @return [void]
      def offered!(name, wanted, offered)
        missing = wanted - offered
        return if missing.empty?

        raise LiveCable::Error, "#{name.inspect} doesn't offer #{missing.join(', ')}, only #{offered.join(', ')}"
      end

      # @param node [Nokogiri::XML::Element]
      # @param attribute [String]
      # @param present [Boolean]
      # @return [void]
      def toggle(node, attribute, present)
        present ? node[attribute] = '' : node.remove_attribute(attribute)
      end

      # @param label [String]
      # @raise [LiveCable::Error] unless the form has the button
      # @return [Nokogiri::XML::Element]
      def submit_button(label)
        buttons = fields.select { |field| %w[submit image].include?(kind(field)) }

        buttons.find { |button| button_label(button) == label } || buttons.find { |button| button['name'] == label } ||
          raise(LiveCable::Error, "The form has no submit button #{label.inspect}, only " \
                                  "#{buttons.map { |button| button_label(button) }.join(', ')}")
      end

      # @param button [Nokogiri::XML::Element]
      # @return [String]
      def button_label(button)
        button.name == 'button' ? button.text.squish : button['value'].to_s
      end

      # @param field [Nokogiri::XML::Element]
      # @param pressed [Nokogiri::XML::Element, nil]
      # @return [Array<Array(String, String)>]
      def entries(field, pressed)
        name = field['name']
        return [] if name.blank?

        case kind(field)
        when *BUTTONS then field == pressed ? [[name, field['value'].to_s]] : []
        when 'file' then []
        when 'checkbox', 'radio' then field.key?('checked') ? [[name, field['value'] || 'on']] : []
        when 'select' then selected(field).map { |option| [name, option_value(option)] }
        when 'textarea' then [[name, field.text]]
        else [[name, field['value'].to_s]]
        end
      end

      # @param select [Nokogiri::XML::Element]
      # @return [Array<Nokogiri::XML::Element>]
      def selected(select)
        options = select.css('option')
        chosen = options.select { |option| option.key?('selected') }
        chosen = chosen.last(1) unless select.key?('multiple')
        chosen = options.reject { |option| disabled_option?(option) }.first(1) if chosen.empty? && dropdown?(select)

        chosen.reject { |option| disabled_option?(option) }
      end

      # @param select [Nokogiri::XML::Element]
      # @return [Boolean] whether it shows one option, which it then always has
      def dropdown?(select)
        !select.key?('multiple') && select['size'].to_i <= 1
      end

      # @param option [Nokogiri::XML::Element]
      # @return [Boolean]
      def disabled_option?(option)
        option.key?('disabled') || option.ancestors('optgroup[disabled]').any?
      end

      # @param option [Nokogiri::XML::Element]
      # @return [String]
      def option_value(option)
        option['value'] || option.text.squish
      end

      # @param field [Nokogiri::XML::Element]
      # @return [String] an input's or button's type, or the element's name
      def kind(field)
        case field.name
        when 'input' then field['type']&.downcase || 'text'
        when 'button' then field['type']&.downcase || 'submit'
        else field.name
        end
      end

      # @return [Array<Array(String, String)>] the form's live-value-* params
      def params
        element.attributes.filter_map do |name, attribute|
          [name.delete_prefix('live-value-').tr('-', '_'), attribute.value] if name.start_with?('live-value-')
        end
      end
    end
  end
end
