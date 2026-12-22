# frozen_string_literal: true

module Live
  class SizePicker < LiveCable::Component
    reactive :largest, -> { 'Large' }

    after_connect { stream_from('sizes') { |label| self.largest = label } }

    # @return [Array<Array(String, String)>]
    def sizes = [%w[s Small], %w[m Medium], ['l', largest]]
  end
end
