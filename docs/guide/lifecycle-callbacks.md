# Lifecycle Callbacks

LiveCable uses ActiveModel::Callbacks to provide lifecycle callbacks that allow you to hook into different stages of a component's lifecycle.

## Available Callbacks

LiveCable provides four events you can hook into:

- **`connect`**: Triggered when the component is first subscribed to the channel (only once per component lifecycle)
- **`disconnect`**: Triggered when the component is unsubscribed from the channel
- **`render`**: Triggered around each render and broadcast, including the initial render and each time a parent renders the component as a child with something changed for it (but not during the HTTP prerender)
- **`dispatch`**: Triggered before each action call and `live-reactive` write the client sends, and nothing else; see [Authorizing Every Message](/guide/architecture#authorizing-every-message)

## Callback Methods

For each lifecycle event, you can define callbacks using standard ActiveModel callback methods:

- `before_connect`, `after_connect`, `around_connect`
- `before_disconnect`, `after_disconnect`, `around_disconnect`
- `before_render`, `after_render`, `around_render`
- `before_dispatch` (only `before`; `throw :abort` skips the message)
- `after_reactive` (only `after`; runs for a client's [`live-reactive` write](/guide/reactive-variables#reacting-to-a-client-s-write))

## Example Usage

```ruby
module Live
  class NotificationBell < LiveCable::Component
    reactive :notifications, -> { [] }
    reactive :unread_count, -> { 0 }

    actions :mark_all_read

    # Load data when the component first connects
    after_connect :load_notifications

    # Compute derived state before every render
    before_render :update_unread_count

    # Record when the user last viewed notifications
    before_disconnect :save_last_seen

    def mark_all_read
      notifications.each { |n| n['read'] = true }
    end

    private

    def load_notifications
      self.notifications = current_user.notifications
                                       .order(created_at: :desc)
                                       .limit(20)
                                       .as_json
    end

    def update_unread_count
      self.unread_count = notifications.count { |n| !n['read'] }
    end

    def save_last_seen
      current_user.update(notifications_last_seen_at: Time.current)
    end
  end
end
```

## Callback Execution Order

### When a Component is Subscribed

1. Component is instantiated
2. The component is attached to its channel, so connection identifiers such as `current_user` are available from here on
3. `before_connect` callbacks run
4. Component is marked as subscribed (only happens once per component lifecycle)
5. `after_connect` callbacks run
6. `before_render` callbacks run
7. Component is rendered and broadcast
8. `after_render` callbacks run

A `before_connect` that throws `:abort` refuses the component, as calling
[`refuse!`](/guide/error-handling#refusing-a-component) there does, with no reason. It is removed from the connection
without running its disconnect callbacks, since it never connected, and nothing the client sends it afterwards runs.
The client keeps the component's markup, sets `data-live-status-value="refused"` and dispatches `live:refused` with
`event.detail.reason` set to `null`. A component the user isn't meant to see is better left out of the template: a
refused child stays on the page, showing its prerendered markup, for as long as its parent keeps rendering it.

```ruby
before_connect :authorize!

private

def authorize!
  throw :abort unless current_user&.member_of?(account)
end
```

To keep the component on the page and refuse only what it's asked to do, use `before_dispatch`; see
[Authorizing Every Message](/guide/architecture#authorizing-every-message).

### On Subsequent Updates

When state changes (action calls, reactive variable mutations):

1. For a message from the client, `before_dispatch` callbacks run; if one throws `:abort`, the action or write is skipped
2. State changes occur; for a `live-reactive` write, `after_reactive` callbacks then run
3. `before_render` callbacks run; if one throws `:abort`, nothing is sent and the page keeps the last render, and
   the next render that isn't halted sends everything that changed in the meantime
4. Component is rendered and broadcast
5. `after_render` callbacks run

### When a Parent Renders a Child

A child rendered inside a connected parent's template is rendered as part of the parent's broadcast:

1. `before_render` callbacks run on the child
2. The child is rendered into the parent's output
3. `after_render` callbacks run on the child

The child's `after_render` runs before the parent's broadcast is sent. An error in one of these callbacks
replaces the parent with the error box.

When the parent renders the child again, it renders it only if something changed for the child since its last
render: one of its own reactive variables, a shared variable it reads, or an Array, Hash or record its parent passed
it that changed in place. Otherwise the page keeps the child as it shows it, and none of these steps run. So a value
a child derives in `before_render` from something LiveCable doesn't track, such as the time or a query, is derived
again only when something it tracks changes: read the query with a
[`reactive_query`](/guide/reactive-variables#query-backed-state), or set the value from an action or a `stream_from`
callback.

The first time a connected parent renders a child, whether on page load or when an action first shows it, the
child hasn't connected yet. Its render callbacks run before its connect callbacks, and connection identifiers such
as `current_user` aren't available in them. When the child then subscribes it runs its connect callbacks, and
renders again only if something changed for it since its parent rendered it, including state it sets in them. Until
it subscribes, nothing renders it on its own: a change for it waits for its subscription, or for its parent to
render it again. Set state its first render needs in `before_render`,
and pass anything that needs the connection from the parent:

```erb
<%= live('profile', id: 'me', name: current_user.name) %>
```

A `before_render` that throws `:abort` keeps the child as it last rendered. On that first render there is nothing
to keep, so the child is left out of the page until the parent renders it again and the callback lets it through. A
change to the child's own state alone doesn't bring it in, since the child has no subscription to send it on. Don't
throw `:abort` to wait for the child to connect.

### During the HTTP Prerender

The page is first rendered over plain HTTP, before any component has connected, and render callbacks do not run
for that render. A value derived in `before_render` shows its initial value in the prerendered HTML until the
component connects and renders again.

Connection identifiers such as `current_user` aren't there either: the page load isn't a socket, and reading one
on the component raises a `NameError` that says so. Initial values, `reactive_query` lambdas and blocks,
collection stream lambdas, and component methods the template calls run for the page load too, and over the socket
when a parent renders the component before it has subscribed, so they must not read one. Read it in
`after_connect`, or pass what they need as a default, such as `live('activity_feed', user_id: current_user.id)`.

A bare `current_user` in the template still works on the page load, because it falls through to the view's own
helper.

### When a Component is Unsubscribed

1. `before_disconnect` callbacks run
2. Streams are stopped and internal references cleared
3. `after_disconnect` callbacks run
4. Component is removed from the connection

The children a component renders are disconnected with it. A child its parent stops rendering is disconnected once
the parent's update has been rendered, without waiting for the client to unsubscribe it. A child that never subscribed
is removed without running these callbacks.

A disconnect callback that raises is reported to `Rails.error`, and the component is still removed. When the tab
closes, the socket's other components are unsubscribed as usual.

## Connection Persistence

::: info Important
The `connect` event fires once per WebSocket subscription. Within a single page, if Stimulus disconnects and reconnects a controller (for example during a parent re-render that morphs the DOM), the existing subscription is reused and `connect` does **not** fire again.

When navigating to a new page with Turbo Drive, a component that is on both pages keeps its subscription, and `connect` does **not** fire again. It **will** fire on the new page for a component that wasn't on the old one, for one the new page renders with different defaults (it is built again from them, with the children it renders, unless it is in a `data-turbo-permanent` element Turbo carries over), and for every component after a [`live_cable_identity_tag`](/api/helpers#live-cable-identity-tag) change, which reopens the socket.

It also fires for a component a Turbo Frame or Turbo Stream took off the page and a later response brings back, for one a frame, stream or Turbo morph renders with different defaults, and for a refused or rejected component a page renders again. See [Subscription Persistence](/guide/architecture#subscription-persistence).
:::

This is particularly useful for:
- Subscribing to external ActionCable channels
- Loading initial data from the database
- Setting up resources that should persist for the lifetime of the component on a page

## Common Use Cases

### Loading Data on Connection

```ruby
after_connect :load_user_preferences

private

def load_user_preferences
  prefs = UserPreference.find_by(user_id: current_user.id)
  return unless prefs

  self.theme = prefs.theme
  self.notifications_enabled = prefs.notifications_enabled
end
```

### Cleaning Up Resources

```ruby
after_disconnect :cleanup_resources

private

def cleanup_resources
  Rails.cache.delete("component_cache_#{live_id}")
  Rails.logger.info("Component #{live_id} disconnected")
end
```

### Tracking Render Performance

```ruby
around_render :track_render_time

private

def track_render_time
  start = Time.now
  yield
  duration = Time.now - start

  if duration > 0.1
    Rails.logger.warn("Slow render: #{duration}s for #{self.class.name}")
  end
end
```

### Subscribing to ActionCable Streams

Use `after_connect` when setting up streams so they're only created once. Streams registered via `stream_from` are automatically stopped when the component disconnects — no cleanup needed.

```ruby
stream :updates, dom_id: ->(update) { "update-#{update['id']}" }

after_connect :subscribe_to_updates

private

def subscribe_to_updates
  stream_from("updates_#{current_user.id}", coder: ActiveSupport::JSON) do |data|
    stream_insert :updates, data, at: :start
  end
end
```

Each update is inserted at the top of a [collection stream](/guide/collection-streams), which keeps none of them on the server.

## Best Practices

### Do

✅ Use `after_connect` for one-time setup (loading data, subscribing to streams)
✅ Use `before_render` for deriving state from reactive variables
✅ Use `before_disconnect` to clean up resources and save state
✅ Keep callback methods focused and single-purpose
✅ Use `around_*` callbacks for wrapping behavior (timing, logging)

### Don't

❌ Don't perform expensive operations in `before_render` (it runs on every render)
❌ Don't mutate reactive variables in `after_render` (the change renders on the connection's next update, so an unconditional write re-renders the component on every action or broadcast, and for a shared variable every component that shares it; derive state in `before_render` instead)
❌ Don't rely on `disconnect` callbacks for critical data saving (connections can drop)
❌ Don't use callbacks for business logic that should be in action methods

## Next Steps

- [Handle actions and events](/guide/actions-events)
- [Stream from ActionCable channels](/guide/streaming)
- [Learn about compound components](/guide/compound-components)
