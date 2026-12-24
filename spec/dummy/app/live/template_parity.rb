# frozen_string_literal: true

module Live
  class TemplateParity < LiveCable::Component
    compound

    reactive :tmpl, -> { 'opassign' }
    reactive :n, -> { 1 }
    reactive :flag, -> { false }
    reactive :items, -> { %w[a b] }
    reactive :name, -> { 'Ann' }

    actions :bump, :toggle, :add_item, :rename, :clear_items

    def variant
      tmpl
    end

    def bump
      self.n += 1
    end

    def toggle
      self.flag = !flag
    end

    def add_item
      items << "i#{items.size}"
    end

    def clear_items
      self.items = []
    end

    def rename
      self.name = "#{name}x"
    end

    def title
      "T#{n}"
    end

    def label
      "L-#{name}"
    end

    def css
      "css-#{n}"
    end

    def total
      "component-total-#{n}"
    end

    def display_name
      name.upcase
    end
  end
end
