# frozen_string_literal: true

class LiveChannel < ActionCable::Channel::Base
  # What the client sends as protocol: from each of these versions on, it
  # applies stream ops tolerantly, and takes a render without its unchanged parts
  STREAM_OPS = 3
  SPARSE_PARTS = 4

  # Private so ActionCable does not expose it as an action the client can call
  delegate :live_connection, to: :connection, private: true

  before_subscribe :ensure_live_connection

  # Each entry point below runs as its own job on ActionCable's worker pool,
  # so each holds the connection's lock for the whole of its work - see
  # LiveCable::Connection#synchronize.

  # @component is assigned as soon as the component is known, so a failure
  # later in here still leaves it for unsubscribed to clean up
  def subscribed
    live_connection.synchronize do
      live_id = "#{params[:component]}/#{params[:id]}"

      @component = live_connection.get_component(live_id)

      # The client replaces a subscription, to send new defaults, by
      # unsubscribing first, but ActionCable may run the two out of order
      if component&.subscribed?
        replaced = component
        @component = nil
        disconnect_replaced(replaced)
      end

      rendered = component.present?

      # Building it here would lose the defaults its parent passed; the parent builds it if it shows it again
      if !component && params[:defaults].blank? && live_connection.claim_abandoned(live_id)
        return broadcast(_status: 'destroy')
      end

      unless component
        @component = LiveCable.instance_from_string(params[:component], params[:id])
        live_connection.add_component(component)
        # Defaults round-trip through the client, so verify the signed blob and
        # bind it to this live_id before trusting it - otherwise a tampered value
        # could set non-writable reactive variables at subscribe time.
        component.defaults = LiveCable::DefaultsSigner.verify(params[:defaults], params[:component], params[:id])
        component.apply_defaults
      end

      raise LiveCable::OutdatedClient if component.class.collection_streams.any? && params[:protocol].to_i < STREAM_OPS

      live_connection.subscribe_component(component, self, rendered:)
    rescue StandardError, ScriptError => error
      live_connection.handle_error(component, error, channel: self)
    end
  end

  # Every batch must be answered - the client holds its loading state until
  # its reply, an _ack or an _error arrives - so nothing raised here may escape
  # to ActionCable, which would only log it and leave the client hanging.
  def receive(data)
    live_connection.synchronize do
      raise LiveCable::Error, 'No component was built, so this subscription cannot receive messages' unless component

      # Destroyed, replaced or refused while the message was on its way. A
      # replacement shares this subscription's identifier, so a destroy would land on it.
      current = live_connection.get_component(component.live_id)
      return if current && !current.equal?(component)
      return broadcast(_status: 'destroy') unless current
      unless component.subscribed?
        raise LiveCable::Error, "#{component.class.name} didn't connect, so it cannot receive messages"
      end

      live_connection.receive(component, data)
    rescue StandardError, ScriptError => error
      live_connection.handle_error(component, error, channel: self)
    end
  end

  def unsubscribed
    return unless component

    live_connection.synchronize do
      # A no-op once a newer subscription for the same component, or its parent, disconnected it
      live_connection.disconnect_component(component)
      @component = nil
    rescue StandardError, ScriptError => error
      # ActionCable stops unsubscribing the socket's other channels at the first that raises
      @component = nil
      Rails.error.report(error)
    end
  end

  # Exposes #transmit, which ActionCable keeps private to the channel.
  def broadcast(data)
    transmit(data)
  end

  private

  # @return [LiveCable::Component, nil]
  attr_reader :component

  # Its replacement is built even if this one fails to disconnect
  def disconnect_replaced(replaced)
    live_connection.disconnect_component(replaced)
  rescue StandardError, ScriptError => error
    Rails.error.report(error)
  end

  def ensure_live_connection
    return if live_connection

    raise LiveCable::Error, "#{connection.class.name} still declares identified_by :live_connection, " \
                            'which shadows the live_connection LiveCable attaches and leaves it nil. ' \
                            'Remove that line and the connect override that set it; see the 0.3.0 ' \
                            'upgrade notes.'
  end
end
