# frozen_string_literal: true

module LiveCable
  # Storage for reactive variable values with automatic change tracking.
  #
  # A Container is a Hash subclass that stores the values of reactive variables
  # for a single component instance. It automatically wraps Arrays and Hashes
  # in Delegators that track mutations, and observes ActiveRecord models
  # directly.
  #
  # @example Basic usage
  #   container = Container.new
  #   container[:username] = "john"           # Stored as-is
  #   container[:tags] = ['ruby', 'rails']    # Wrapped in Delegator
  #   container[:tags] << 'rspec'             # Automatically marks :tags as dirty
  #
  # Architecture:
  # - Each component instance has its own Container (identified by live_id)
  # - Shared reactive variables use a special SHARED_CONTAINER
  # - During message processing, mutations are tracked in a changeset
  # - After message processing, components with dirty changesets are re-rendered
  # - A render consumes the names that were pending when it started; a name
  #   first marked while it ran, or marked once it is done, stays pending for
  #   the next cycle
  #
  # Change Tracking:
  # 1. Value is stored via []=
  # 2. If value is an Array/Hash, it's wrapped in a Delegator; a model is stored as is
  # 3. The Delegator or model holds the container's observer
  # 4. When value is mutated, observers mark the variable as dirty
  # 5. Component re-renders if changeset contains the variable
  class Container < Hash
    # @param args [Array] Arguments passed to Hash.new
    def initialize(...)
      super
      @changeset = []
      @marks = 0
      @marked_at = {}
    end

    # Store a value in the container, automatically wrapping supported types
    # in Delegators for change tracking.
    #
    # @param key [Symbol] The reactive variable name
    # @param value [Object] The value to store
    # @return [Object] The stored value (possibly wrapped in a Delegator)
    #
    # @example Storing different types
    #   container[:count] = 0                    # Number - stored as-is
    #   container[:tags] = ['ruby']              # Array - wrapped in Delegator
    #   container[:user] = User.new              # ActiveRecord - stored as is, observed
    def []=(key, value)
      # Remove observer from the old value so it stops notifying this container
      remove_observer_from(self[key], key)

      # ActiveRecord models get observers attached directly
      if value.is_a?(ModelObserver)
        value.add_live_cable_observer(observer, key)
      end

      # If value is already a Delegator, add observer and store as-is
      if value.is_a?(Delegator)
        value.add_live_cable_observer(observer, key)
        super
      else
        # Wrap supported types in Delegators for change tracking
        super(key, Delegator.create_if_supported(Delegator.unwrap(value), key, observer))
      end
    end

    # Mark one or more variables as dirty (changed).
    # Dirty variables will trigger a re-render of their component.
    #
    # @param variables [Array<Symbol>] Variable names to mark as dirty
    # @return [void]
    #
    # @example
    #   container.mark_dirty(:username, :email)
    def mark_dirty(*variables)
      self.marks += 1
      variables.each { |variable| marked_at[variable] = marks }
      @changeset |= variables # Union operator keeps values unique
    end

    # @return [Integer] how many times #mark_dirty has been called, to pass
    #   to #marked_since
    attr_reader :marks

    # @param mark [Integer] a count #marks returned
    # @return [Array<Symbol>] the names marked since #marks returned it
    def marked_since(mark)
      return [] if marks == mark

      marked_at.filter_map { |variable, at| variable if at > mark }
    end

    # Returns the list of variables that changed since a render last shipped them.
    # Never changed in place: marking or consuming replaces it, so a render
    # holds it as its snapshot.
    #
    # @return [Array<Symbol>] List of dirty variable names
    attr_reader :changeset

    # Check if any variables have changed.
    #
    # @return [Boolean] true if changeset is not empty
    def changed?
      !@changeset.empty?
    end

    # Clear the changeset, as when a component's state is abandoned.
    #
    # @return [void]
    def reset_changeset
      @changeset = []
    end

    # Clear the given names, which a render has shipped.
    #
    # @param names [Array<Symbol>]
    # @return [void]
    def consume(names)
      @changeset -= names
    end

    # Get or create the observer for this container.
    # Each container has exactly one observer instance.
    #
    # @return [LiveCable::Observer] The observer instance
    def observer
      @observer ||= Observer.new(self)
    end

    # Clean up all observer references to prevent memory leaks.
    # This breaks the reference chain between delegators, observers, and the container.
    #
    # Should be called when the component is destroyed.
    #
    # @return [void]
    def cleanup
      # Remove this container's observer from all delegated values
      # Note: We only remove this specific observer, not all observers,
      # because the same object might be shared across multiple containers
      each do |variable, value|
        remove_observer_from(value, variable)
      end

      # Clear the container's data
      clear
      reset_changeset
      @observer&.detach
      @observer = nil
    end

    private

    # @return [Integer]
    attr_writer :marks

    # @return [Hash{Symbol => Integer}] the value of #marks when each name was last marked
    attr_reader :marked_at

    def remove_observer_from(value, key)
      value.try(:remove_live_cable_observer, observer, key)
    end
  end
end
