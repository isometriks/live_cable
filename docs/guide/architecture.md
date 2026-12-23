# Architecture

Understanding LiveCable's architecture helps you build better components and debug issues effectively.

## High-Level Overview

```
Browser                    Server
┌─────────────────┐       ┌──────────────────────┐
│  Stimulus       │       │  LiveCable           │
│  Controller     │◄─────►│  Component           │
│                 │ Cable │                      │
│  - UI Events    │       │  - State             │
│  - DOM Updates  │       │  - Business Logic    │
└─────────────────┘       │  - Rendering         │
                          └──────────────────────┘
```

## Component Lifecycle

### 1. Initial Render (Server-Side)

When a page loads:

```
User Request → Rails Controller → View renders `live` helper
                                 → Component instantiated
                                 → Component rendered to HTML
                                 → HTML sent to browser
```

At this stage, the component has no live connection yet. It's just plain HTML with Stimulus data attributes.

### 2. WebSocket Connection

When the page loads in the browser:

```
Stimulus Controller connects → ActionCable subscription created, with the
                               page's path and query
                             → Server creates or retrieves component
                             → Channel attached, stream started
                             → before_connect callbacks run
                             → after_connect callbacks run
                             → Component broadcasts current state
```

### 3. User Interaction

When the user interacts with the component:

```
User clicks button → Stimulus dispatches action
                  → ActionCable sends message to server
                  → Server calls whitelisted action method
                  → Action updates reactive variables
                  → Container marks variables as dirty
                  → before_render callbacks run
                  → Component re-renders
                  → after_render callbacks run
                  → HTML broadcasted to client
                  → morphdom updates DOM
```

### 4. Stimulus Reconnection (Within a Page)

When Stimulus disconnects and reconnects a controller on the same page — for example during a parent component re-render that morphs the DOM, or when a list is sorted — the subscription is kept alive:

```
Stimulus controller disconnects → Subscription persists
                                → Server-side component kept alive

Stimulus controller reconnects  → Reuses existing subscription
                                → Component already exists on server
                                → Component broadcasts current state
```

### 5. Turbo Navigation

When the user navigates to a new page with Turbo Drive:

```
User navigates away → Subscriptions for components not on new page are closed
                    → Server-side components are disconnected and removed
                    → WebSocket connection itself stays open
                    → Components present on both pages keep their subscriptions,
                      unless the new page renders them with different defaults

User navigates back → Page is freshly fetched from the server (not from cache)
                    → Components are re-rendered in the HTTP response
                    → Stimulus controllers connect and create new subscriptions
                    → Server builds each component again from its signed defaults
                    → Components broadcast current state
```

LiveCable adds `<meta name="turbo-cache-control" content="no-cache">` to any page with live components, preventing Turbo from restoring a stale snapshot on back/forward navigation. It checks again after each Turbo Frame render and Turbo Stream action, so a page whose first live component arrives by a frame or stream isn't cached either.

## Core Components

### LiveCable::Component

The base class for all live components.

**Responsibilities:**
- Define reactive variables and shared state
- Whitelist callable actions
- Implement business logic
- Render views

**Key Methods:**
- `reactive` - Define reactive variables
- `actions` - Whitelist action methods
- `broadcast_render` - Trigger a render and broadcast

### LiveCable::Connection

Manages the lifecycle of components for a single WebSocket connection.

**Responsibilities:**
- Store component instances
- Manage containers (state storage)
- Route actions to components
- Coordinate rendering

**Key Methods:**
- `add_component` - Register a new component
- `get` / `set` - Read/write reactive variables
- `dirty` - Mark variables as changed
- `broadcast_changeset` - Render all dirty components

### LiveCable::Stream

One per [collection stream](/guide/collection-streams) a component declares,
created when first used. It holds the row ops queued since the last render that
reached the page, and whether the next one must refill the stream from its
lambda. It never holds rows.

### LiveCable::Container

Stores reactive variable values for a component.

**Responsibilities:**
- Store variable values
- Track which variables are dirty
- Wrap Arrays and Hashes in Delegators for change tracking
- Attach observers to track mutations, on the wrapper or on a model itself

**Key Features:**
- Hash subclass for simple key-value storage
- Automatic wrapping of Arrays and Hashes; ActiveRecord models are observed directly
- Changeset tracking for efficient re-rendering

### LiveCable::Delegator

Transparent proxy for Arrays and Hashes. ActiveRecord models aren't wrapped:
`LiveCable::ModelObserver` watches writes on the record itself, and a model
read from a reactive collection gets the collection's observers.

**Responsibilities:**
- Intercept mutating method calls
- Notify observers when changes occur
- Support nested structures

**Example:**
```ruby
# When you do this:
items << 'new item'

# Behind the scenes:
delegator = LiveCable::Delegator.new(['item1'])
delegator.add_live_cable_observer(observer, :items)
delegator << 'new item'  # Calls observer.notify(:items)
```

### LiveCable::Observer

Notifies containers when delegated values change.

**Responsibilities:**
- Receive change notifications from Delegators
- Mark variables as dirty in containers

## Change Tracking System

### How Mutations Trigger Re-renders

1. **Reactive variable is set:**
   ```ruby
   self.items = []
   ```

2. **Container wraps value in Delegator:**
   ```ruby
   container[:items] = Delegator.create_if_supported([], :items, observer)
   ```

3. **User mutates the value:**
   ```ruby
   items << 'new item'
   ```

4. **Delegator notifies observer:** each mutating method is generated to
   notify the observers, then call the wrapped method. Wrappers in the
   arguments are swapped for the values they wrap, so the stored data never
   holds one:
   ```ruby
   define_method(:<<) do |*args|
     notify_live_cable_observers
     __getobj__.<<(*Delegator.unwrap(args))
   end
   ```

5. **Observer marks variable dirty:**
   ```ruby
   def notify(variable)
     container.mark_dirty(variable)
   end
   ```

6. **Container adds to changeset:**
   ```ruby
   def mark_dirty(*variables)
     @changeset |= variables
   end
   ```

7. **After action completes, broadcast changeset:**
   ```ruby
   def broadcast_changeset
     components.each do |component|
       if container_changed? || shared_variables_changed?
         component.broadcast_render
       end
     end
   end
   ```

## Subscription Persistence

Traditional ActionCable subscriptions are destroyed whenever a Stimulus controller disconnects. LiveCable keeps them alive across Stimulus disconnects that happen within the same page — for example when a parent component re-renders and morphs its children, or when a sortable list reorders its items.

### Without Persistence (Standard ActionCable)
```
Stimulus disconnects → Subscription destroyed
Stimulus reconnects  → New subscription → Full reconnection overhead
```

### With Persistence (LiveCable)
```
Stimulus disconnects → Subscription persists → Server component kept alive
Stimulus reconnects  → Reuses subscription  → No reconnection overhead
```

**Benefits:**
- No WebSocket churn during parent re-renders or DOM sorts
- No race conditions from rapid connect/disconnect cycles
- Server-side state survives within-page Stimulus reconnects

**Turbo Drive navigations are handled separately.** When navigating to a new page, subscriptions for components that do not appear on the new page are closed and their server-side instances removed. The underlying WebSocket connection stays open. Components that appear on both pages — such as a persistent nav widget — keep their subscriptions, and so do the components they render inline in their `.live.erb` templates.

A component on both pages keeps its subscription only if the new page renders it with the same defaults. Defaults are what a component is built from - an account id, a record id - so when they differ, the client closes the old subscription and the server builds the component again from the new page's defaults. The components it renders inline are closed and built again with it. A Turbo Frame navigation or a Turbo Stream action that renders a component again with different defaults does the same. Equal defaults always sign to the same `live-defaults` blob, which is what the client compares. A default that changes on every render, such as `Time.current`, therefore rebuilds the component on every visit; keep defaults to what identifies the component's subject. A Turbo preview of a cached page changes nothing - the page that follows it decides.

Turbo keeps an element marked `data-turbo-permanent` in place when the new page has a permanent element with the same `id`, and drops the new page's copy. A component in such an element keeps its subscription, and the components it renders inline keep theirs, whatever defaults the new page gives it, as long as the new page's copy renders the same component with the same `id`. If the copy is an empty placeholder, or holds a different component, Turbo still carries the old element over, but the client closes the subscriptions inside it: each component connects again as a new one and loses its state. Render the same component in every page's copy of the element.

**Turbo Frames and Turbo Streams** change part of the page without a visit. Once a frame has rendered, or a stream action such as `remove`, `replace` or `update` has run, the client closes the subscriptions of the components whose elements it took off the page, and of the components they render inline, and the server disconnects them: their `disconnect` callbacks run and their `stream_from` callbacks stop. A component the new markup renders again with the same `id` and defaults keeps its subscription and its state, as on a Drive visit. So does one the same stream response puts back, as a `remove` followed by an `append` of the same component does. One a later response brings back is built afresh. Only what the frame or the stream's targets held is closed: a component your own JavaScript takes off the page keeps its subscription until the next Drive visit, so putting it back in the meantime finds it as it was.

**Turbo morphing** - a page refresh with `turbo_refreshes_with method: :morph` or `broadcasts_refreshes`, a stream action with `method: :morph`, a `<turbo-frame refresh="morph">` reload - would morph each component's element towards the new markup, which shows a throwaway instance's initial state. LiveCable cancels Turbo's `turbo:before-morph-element` event for a component's root element, so Turbo never morphs a live component. One the new markup renders with the same `id` and defaults stays exactly as it is: its state, the components it renders inline and any pending [loading states](/guide/loading-states). One the new markup renders with other defaults, or replaces with other markup, is swapped for the new markup instead of morphed into it, so it is built again from the new defaults as on a Drive visit. So is one the server refused or rejected. The rest of the page morphs as usual.

**Implementation:**
The subscription manager tracks subscriptions by `live_id`. On each Turbo navigation it compares the current subscriptions against the incoming page's components and only closes those that are truly leaving. Before a frame render or stream action it notes the components inside the frame or the action's targets, and afterwards closes those of them whose element is no longer on the page.

## Rendering Pipeline

LiveCable's rendering pipeline has two modes depending on whether you use `.live.erb` templates:

### Standard Rendering (.html.erb)

**Simple but less efficient:**

1. **Component renders to complete HTML string**
2. **Full HTML sent over WebSocket**
3. **morphdom diffs against current DOM**
4. **Changed elements are updated**

This works fine but sends redundant static HTML on every update.

### Partial Rendering (.live.erb)

**Advanced and highly efficient:** See [Partial Rendering Guide](/guide/partial-rendering) for complete details.

#### How It Works

1. **Template compiled into parts** the first time it renders, and cached like any Rails template
2. **Dependencies tracked** using static analysis
3. **Only changed parts sent** over WebSocket
4. **Client reconstructs HTML** from partial updates

**Performance:** Up to 90% bandwidth reduction!

#### Child Component Optimization

The partial rendering system also solves the "double-render" problem with child components:

- **Before:** Child rendered in parent HTML, then re-rendered when its controller connected
- **After:** Child HTML included in parent's render result, reused when controller connects
- **Result:** No redundant renders!

### morphdom Integration

Once HTML is assembled (from parts or full render), morphdom updates the DOM:

1. **New HTML created** from parts or full render
2. **morphdom diffs** against current DOM
3. **Only changed elements updated**
4. **Event listeners and component state preserved**

A render whose only changes are [row ops](/guide/partial-rendering#row-ops) on keyed loops skips the rebuild: the client inserts, moves and removes the rows' elements directly and morphs only the rows that changed, so its work grows with the rows that changed rather than with the component. A reply that ends a loading state another render arrived during is rebuilt and morphed whole, so the elements that waited on it catch up.

### Collection Streams

A [collection stream](/guide/collection-streams) is a keyed loop whose rows the
server doesn't keep. When the template compiles, `live_stream_for` becomes a
loop node at a fixed path through the template's control blocks, and its row
becomes a method of its own on the renderer, so one row can render without the
template running. The row's element gets `id="<key>"` there too.

A render that sends the stream whole (the first socket render, a refill, a
stream shown again) runs the lambda and sends an ordinary keyed loop node
with more keys: `st`, the stream's name, `l`, its limit, if it has one, and
`ik` when LiveCable adds the row's `id`, which the client then fills from the
row's key.
The ops queued before that render are applied to the node on the server, so it
arrives as one node. The server then keeps a placeholder at the stream's path
in place of the rows, which is how it knows the page holds the stream.

After that, ops go out as a loop diff at the stream's path, in the same
`a`/`p`/`u`/`d` vocabulary as any [keyed loop](/guide/partial-rendering#row-ops),
nested in the diffs of the branches around it:

```json
{
  "h": "f2dfc5e7b3ce",
  "p": { "1": { "d": { "1": { "o": [
    ["a", "messages_message_3", ["Cy", "three"]],
    ["d", "messages_message_2"]
  ] } } } }
}
```

A component is selected for a render when the page holds one of its streams
and that stream has ops or a reset queued. If nothing else changed, no part of
its template runs: a stream pass renders only the queued rows and writes their
ops into the part at the stream's path. A part that does re-run leaves a held
stream as it is, and the stream's ops join that part's diff. Ops for a stream
the page doesn't hold, because a branch hides it, are dropped at the end of the
update.

The page stores the rows in its copy of the component's render, applies each
op there (trimming to `l`), and then patches the rows inside the
`live-stream` container directly when the frame carried nothing but row ops.
Anything else, or anything it can't place exactly, rebuilds and morphs the
component from that copy. See
[Patching Rows in Place](/guide/partial-rendering#patching-rows-in-place).

An insert of a key the page holds replaces that row where it is, and an update
or delete of a key it doesn't hold does nothing, because the server doesn't
know which rows the page has. Clients before 0.8 move a re-inserted row instead,
so a client since 0.8 subscribes with `protocol: 3` or higher, and a component
that declares streams shows an older page "This page is out of date. Reload to
continue."

### Special Attributes

- **`live-ignore`**: Skip updating this element and its children, such as a `<turbo-frame>` Turbo navigates or a third-party widget (see [`live-ignore`](/api/helpers#live-ignore))
- **`live-key`**: Identifies a row of a list, so morphdom moves its element instead of rebuilding it (see [Row Keys](/guide/partial-rendering#row-keys))

### Performance Comparison

| Scenario | `.html.erb` | `.live.erb` |
|----------|-------------|-------------|
| **Initial render** | 1 KB HTML | 1 KB (all parts) |
| **Single variable change** | 1 KB HTML | ~100 bytes (one part) |
| **Template switch** | 1 KB HTML | ~500 bytes (dynamic parts only) |
| **10 rapid changes** | 10 KB | ~1 KB total |

**For detailed information, see the [Partial Rendering Guide](/guide/partial-rendering).**

## Security

### Action Whitelisting

Only explicitly declared actions can be called from the frontend:

```ruby
actions :safe_method, :another_safe_method

def safe_method
  # Callable from frontend
end

def internal_method
  # Not callable - will raise error
end
```

### Writable Variables and Defaults

The client can set a reactive variable only if it is declared
`writable: true`; a `live-reactive` write to any other is refused. A shared
variable is writable only if every class that shares the name declares it
`writable: true`, since the client chooses which components to subscribe.

A top-level component's defaults travel through the page and come back from
the browser when it subscribes, so they are signed: the `live-defaults`
attribute is an opaque blob, signed with a key derived from `secret_key_base`
and bound to the component's name and id. A blob that has been edited, was
never signed, or was issued to a different component or id applies no defaults
at all, even one whose `live_id` reads the same, such as `counter` with id
`deep/1` and `counter/deep` with id `1`. That is what makes it safe to seed a
non-writable variable from a default -
`reactive :user, ->(c) { User.find(c.defaults[:user_id]) }`. Two such
components still share a `live_id`, so one page can't show both; keep slashes
out of ids built from user input.

The blob is signed, not encrypted: anyone who can see the page can decode
the defaults, so never pass a secret, and keep them small. It is JSON, so a
default comes back as its JSON form - a Symbol or Time as a String, a nested
Hash with String keys, sorted, so equal hashes built in a different order
sign to the same blob. A top-level component is prerendered with that same
form, so the page and the connected render agree. A record's JSON form is
every one of its attributes, and most other objects' is their instance
variables, so a default that is or holds anything but strings, symbols,
numbers, booleans, `nil`, times, dates and permitted params, in Arrays and
Hashes, raises an `ArgumentError`: pass an id. In development and test LiveCable logs a
warning for a Symbol, Time or other default that comes back changed.

A child rendered by its parent gets its defaults on the server as the Ruby
values the parent passed when it creates the child. They don't pass through
the page, so they can be records or any other object. They apply only to a
child the parent creates, though: a client that subscribes to the child's
`live_id` before its parent renders it gets an instance with no defaults, and
the parent then keeps that instance. So don't rely on a child's default alone
for something the client mustn't change, such as a read-only flag; derive it
on the server, from a connection identifier for example.

Signing proves the server wrote the value, not that it is still true. A page
left open for a week subscribes with the defaults it was rendered with, and
rotating `secret_key_base` invalidates every page already rendered (they
subscribe with no defaults). Re-check anything that can change underneath a
page - a membership, a permission - when the component connects, rather than
trusting the default alone.

### Authorizing Every Message

`actions` and `writable: true` say what the client may call at all.
`before_dispatch` decides whether this client may, at this moment. It runs
before every action call and every `live-reactive` write the client sends,
after the checks above, and before nothing else: not before your own
assignments to a reactive variable, not before the defaults applied when a
component subscribes, and not before a `stream_from` callback. Declare it once
on a base class and every component inherits it:

```ruby
class ApplicationComponent < LiveCable::Component
  before_dispatch :authorize!

  private

  def authorize!
    throw :abort unless current_user&.member_of?(account)
  end
end
```

`current_dispatch` describes the message while the callbacks, and the action
or write itself, run:

| Method | Action | Reactive write |
|---|---|---|
| `kind` | `:action` | `:reactive` |
| `name` | the action, e.g. `:archive` | the variable, e.g. `:title` |
| `params` | the action's `ActionController::Parameters` | `nil` |
| `value` | `nil` | the value being written |

`before_dispatch` takes `if:` and `unless:` like any ActiveModel callback, so
`before_dispatch :authorize_admin!, if: -> { current_dispatch.name == :destroy_all }`
guards a single action.

A callback turns a message away in one of three ways:

- **`throw :abort`** skips the message quietly. The client still gets its
  reply, so its loading state clears, and anything the callback changed is
  re-rendered. A refused write leaves the input showing what was typed;
  `dirty(current_dispatch.name)` before the `throw` re-renders the variable's
  server value over it.
- **Raising** goes the way an error in an action goes: to the component's
  `rescue_from` handlers, or to the error box when none takes it (see
  [Error Handling](/guide/error-handling)).
- **`refuse!(reason)`** stops the component for good: the client keeps its
  markup, takes the `refused` status and dispatches `live:refused` (see
  [Refusing a Component](/guide/error-handling#refusing-a-component)).

What happens after a message is turned away is yours to choose. Re-render with
a message, as above; `refuse!` the component; `destroy` it to unsubscribe it;
or, when the socket itself
should no longer be trusted, close it with
`channel.connection.close(reconnect: true)`. The client reconnects, and the new
handshake runs your connection's `connect` against the current session.

### Cross-Site Requests

LiveCable does not verify a CSRF token on messages. A WebSocket is protected
at its handshake, and Rails does that twice over:

- ActionCable only accepts a handshake whose `Origin` header is the
  application's own host, or one listed in
  `config.action_cable.allowed_request_origins`. Browsers set that header
  themselves, and a cross-site page cannot forge it.
- The session cookie is `SameSite=Lax` by default, and browsers do not send a
  Lax cookie on a cross-site WebSocket handshake at all.

Keep `config.action_cable.disable_request_forgery_protection` off in
production. It is the one setting that removes the first of those layers, and
every LiveCable action runs with whatever identity the handshake established.

### Sign-in, Sign-out and Revocation

LiveCable needs no identifiers, and a connection without `identified_by` has
no identity that can go stale. The rest of this section is for applications
that authenticate their sockets.

If `connect` identifies who is on the other end — `identified_by :current_user`
is Devise's convention, but the name is yours — that happens once, at the
handshake, and the socket never sees the session again; it has no way to,
since a WebSocket receives no cookies after it opens. Turbo Drive keeps the
page's JavaScript, and so the socket, alive across navigations, which means a
socket outlives a sign-out or sign-in in the same tab and carries on with the
identity it was opened with. This is true of every channel on the socket, not
only LiveCable's. Reject anonymous handshakes with
`reject_unauthorized_connection` in `connect` if your components need a user,
and close sockets whose identity has changed, as below.

#### The tab where it happened

Put `live_cable_identity_tag` in your layout's `<head>`, passing what your
`connect` identifies by:

```erb
<%= live_cable_identity_tag(current_user) %>
```

It renders a meta tag carrying a digest of those values, keyed with
`secret_key_base`, so the page never shows them. It works like
`data-turbo-track="reload"`: when a Turbo visit brings a different digest from
the one the socket was opened under, the client closes the socket and opens a
new one before the new page's components subscribe. The new handshake runs
`connect` against the current session, and the components are built again
from their defaults, as the new identity, with no extra request. A signed-out
`current_user` is `nil`, which digests differently from any user, so signing
out counts too. A page without the tag changes nothing.

#### Other tabs and devices

The tag acts on Turbo visits in its own tab; other tabs keep their sockets
until they navigate. Close a user's sockets everywhere with ActionCable's own
API:

```ruby
ActionCable.server.remote_connections.where(current_user: user).disconnect
```

The client reconnects by itself, and the handshake runs `connect` again.
`where` has to be given every identifier your connection declares, each with
the value `connect` assigned: a connection `identified_by :current_user,
:true_user` is reached by `where(current_user: user, true_user: nil)` while
nobody is impersonating, and not by `where(current_user: user)` at all.
LiveCable declares no identifiers of its own - `live_connection` is attached to
the connection separately - so the identity is made of yours alone. A socket
whose identifiers are all `nil`, a signed-out visitor's, can't be named; the
identity tag is what moves that one on.

With Devise, one hook covers sign-out:

```ruby
# config/initializers/action_cable_sign_out.rb
# current_user: is whatever your connection's identified_by declares
Warden::Manager.before_logout do |user, _auth, _opts|
  ActionCable.server.remote_connections.where(current_user: user).disconnect if user
end
```

Sign-in needs no hook of its own: the tab that signed in has the identity tag,
and other tabs were signed out, so their sockets carry no identity to misuse.
Devise can sign a user in over another without signing the first out, and
then `before_logout` doesn't run - and Warden's `after_set_user` is given only
the new user, so it can't name the old one's sockets either. If your
application switches users that way (an admin "log in as"), call `sign_out`
before `sign_in`.

#### A Refused Socket

After those disconnects the client reconnects, and the new handshake runs
`connect` against the session as it is now. For a tab that was signed out,
`reject_unauthorized_connection` refuses it, and ActionCable stops
reconnecting for good. Nothing would bring the components back, so they don't
wait as if something might: each component's root gets
`data-live-status-value="refused"`, messages held for a reconnect are dropped,
loading states end, and anything sent while refused is dropped too. Then a
bubbling `live:refused` event fires on `document`, once for the whole page:

```javascript
document.addEventListener('live:refused', (event) => {
  if (event.detail.reason !== 'unauthorized') return

  // At most one reload a minute per tab
  const last = Number(sessionStorage.getItem('live-refused-reload'))
  if (Date.now() - last < 60_000) return

  sessionStorage.setItem('live-refused-reload', String(Date.now()))
  window.location.reload()
})
```

Keep the guard. If your cable's `connect` refuses a session that your HTTP
authentication accepts, because of a check only the cable makes, the
reloaded page is refused again, and without it the tab reloads forever.

`event.detail.reason` is the reason the server gave as it closed the socket:
`'unauthorized'` from `reject_unauthorized_connection`, `'remote'` from
`remote_connections.where(...).disconnect(reconnect: false)`, or `null` when
it gave none. `event.detail.components` is how many components the refusal
stopped.

LiveCable doesn't reload by itself, since a reload would lose whatever the
user had typed. A reload sends the tab through your HTTP authentication, which
can redirect to the sign-in page. You could instead show a "You've been signed
out" notice with a sign-in link, or `Turbo.visit` the sign-in page so it
returns the user here afterwards. Style the status so the components stop
looking like they're loading:

```css
[data-live-status-value="refused"] { opacity: 0.5; pointer-events: none; }
```

A refusal is final until the page reloads, or until a Turbo visit brings a
different [identity tag](#the-tab-where-it-happened), as when the user signs
in again in the same tab. Then the client opens the socket again, and every
component still on the page, including one kept from the page before,
subscribes as the new session and leaves `refused` with its first render.
What the components send in the meantime is held for that, as across a
reconnect. A component subscribing for the first time, as on a page that
renders a new one, opens the socket again too: ActionCable opens a closed
socket for every new subscription.

#### Revocation

Access can change without anyone signing in or out: a membership removed, a
role changed, an account suspended. LiveCable can't see that; only your
application knows, so disconnect the user's sockets where it makes the change:

```ruby
class Membership < ApplicationRecord
  after_destroy_commit do
    ActionCable.server.remote_connections.where(current_user: user).disconnect
  end
end
```

The user is still signed in, so the handshake succeeds; what refuses them is
your own checks running against the rebuilt components. A `before_dispatch`
that checks the membership refuses their next message even without the
disconnect, but until the socket closes their components keep showing what
they showed, and `stream_from` callbacks keep pushing updates into them. Have
those checks call [`refuse!`](/guide/error-handling#refusing-a-component)
rather than raise: the component then stops with the `refused` status and the
same `live:refused` event as a refused socket, instead of an error box.

#### A Rejected Subscription

LiveCable's channel never rejects a subscription itself, but an application
can, from a `before_subscribe` it adds to `LiveChannel`. Throw `:abort` after
`reject`, or `subscribed` still runs and builds the component:

```ruby
# config/initializers/live_cable.rb
Rails.application.config.to_prepare do
  LiveChannel.before_subscribe do
    unless current_user&.active?
      reject
      throw :abort
    end
  end
end
```

The rejected component keeps its markup and gets
`data-live-status-value="rejected"`. Its loading state ends, anything it
held or sends afterwards is dropped, and a bubbling `live:rejected` event
fires from its root. It subscribes again only when a new page renders it.

## Performance Considerations

### Efficient Re-rendering

- Only components with dirty variables are re-rendered
- A render clears the changes that were pending when it started; a change made once it is done, such as in
  `after_render`, renders on the connection's next update
- A render in which no part re-renders, or whose control blocks re-run to
  the same values, isn't sent; the message it answers gets an `_ack` instead
- Renders over the socket build the env for each page once per connection,
  from the socket's own request (see
  [Rendering Over the Socket](/guide/components#rendering-over-the-socket)),
  and a fresh request, response, flash, controller and view on a copy of it
  each time, so nothing one render sets or memoizes on them carries over to
  the next. The session is the socket's, shared by every render on it
- morphdom minimizes actual DOM manipulations

### Memory Management

- Components are cleaned up when connections close
- Collection streams keep no rows between renders: only the ops queued for the
  next one
- Containers are destroyed when components are removed
- Observers are detached when values are replaced

### Scalability

- Each WebSocket connection has its own component instances
- Shared variables use a single container per connection
- ActionCable handles WebSocket scaling natively

### Concurrency

ActionCable reads every socket on one thread, but it doesn't process them
there. Each incoming message, each subscribe and unsubscribe, and each
`stream_from` broadcast becomes a separate job on a worker pool
(`config.action_cable.worker_pool_size`, 4 by default) shared by the whole
server, and nothing keeps two jobs from the same socket apart. That suits a
channel that keeps no state between messages. A LiveCable connection does keep
state - its components and their reactive variables - so LiveCable serialises
the work itself: each of those jobs holds a per-connection lock for its whole
duration, action and render included.

What that guarantees: within one connection, an action runs start to finish
before a `stream_from` callback sees its component, and the reverse. A callback
that reloads a collection from the database can't land between an action's
save and the push that follows it.

LiveCable also queues a socket's `LiveChannel` messages, subscribes,
unsubscribes and broadcasts as they arrive, and runs them oldest first, one job
at a time. The server applies messages in the order the client sent them: a
burst of `live-reactive` updates followed by a submit, or
the messages a component held while the socket was down, can't overtake one
another. Your own channels on the same socket are left to ActionCable as they
were.

One busy socket can't hold up the others: however much it has waiting, it uses
one worker thread, and other sockets' work gets its turn between two pieces of
its own. What a slow action does hold is that one thread, so four sockets each
running one still fill the default pool. If your actions are slow, raise
`worker_pool_size` (and the database pool with it), or move the slow part to a
background job and let it broadcast back.

Work you start on threads of your own - a `Thread.new` in `after_connect`,
say - is outside all of this. Wrap anything it does to a component in
`live_connection.synchronize { ... }`.

## Debugging Tips

### Read the ActionCable Log

ActionCable logs each message a component receives, and the start of each one it sends, to the Rails log at the `debug` level, which is the default in development. To see them elsewhere, lower the log level for the application:

```ruby
# config/environments/staging.rb
config.log_level = :debug
```

Form fields and `live-reactive` writes are logged under their own names, so [`config.filter_parameters`](https://guides.rubyonrails.org/configuring.html#config-filter-parameters) hides what it lists, as it does for a request. The start of a render is logged as sent, so don't render a secret back to the page.

### Inspect Component State

In the browser console, Stimulus controllers can be inspected via your application instance:

```javascript
// Get all LiveCable controllers
application.controllers.filter(c => c.identifier === 'live')

// Get component data from a controller's element
controller.element.dataset.liveIdValue
controller.element.dataset.liveComponentValue
```

### Add Render Logging

Add logging to your components using lifecycle callbacks:

```ruby
after_render do
  Rails.logger.debug("Rendered #{self.class.name}")
end
```

## Next Steps

- [Read the Component API reference](/api/component)
- [Explore the view helpers](/api/helpers)
- [Learn about lifecycle callbacks](/guide/lifecycle-callbacks)
