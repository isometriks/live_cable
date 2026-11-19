# frozen_string_literal: true

module Live
  class ReaderOverride < LiveCable::Component
    reactive :price, -> { 10 }
    reactive :rate, -> { 1 }
    reactive :other, -> { 0 }
    reactive :owner, -> { 'ann' }, shared: true

    actions :raise_rate, :bump_other

    def price
      rate * 10
    end

    def owner
      rate > 1 ? 'ANN' : 'ann'
    end

    def raise_rate
      self.rate += 1
    end

    def bump_other
      self.other += 1
    end
  end
end
