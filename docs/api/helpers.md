# View Helpers

LiveCable provides view helpers for rendering components and their markup.

## `live`

Renders a live component in a view.

**Signature:**
```ruby
live(component_name, id:, **defaults)
```

**Parameters:**
- `component_name` (String) - Component path (e.g., `'counter'`, `'chat/room'`)
- `id` (String, ActiveRecord model) - Identifier for the component instance, unique within the component type. If an ActiveRecord model is passed, it is converted using `dom_id`. It can be built from user input: it is escaped wherever it goes into the page. Keep slashes out of such an id when one component's name is a namespace of another's, since `counter` with id `deep/1` and `counter/deep` with id `1` share a live id (see [Components](/guide/components))
- `**defaults` (Hash) - Default values for reactive variables. A top-level component's defaults are signed into the page as JSON, so pass JSON-safe values and no secrets. Passing it a record, or any other object that isn't JSON-native, raises `ArgumentError`; pass the record's id. Permitted params (`params.permit(:status)`) arrive as a Hash

**Returns:** String (HTML)

### Examples

**Simple usage:**
```erb
<%= live('counter', id: 'my-counter') %>
```

**With default values:**
```erb
<%= live('counter', id: 'header-counter', count: 10) %>
```

**Namespaced components:**
```erb
<%= live('chat/room', id: "room-#{@room.id}", room_id: @room.id) %>
```

**With an ActiveRecord model:**
```erb
<%= live('chat/room', id: @room, room_id: @room.id) %>
```

### Rendering Component Instances

If you already have a component instance, use `render` directly instead:

```erb
<%
  @counter = Live::Counter.new('my-counter', count: 10)
%>
<%= render(@counter) %>
```

### Component Resolution

The helper converts string paths to component classes:
- `'counter'` → `Live::Counter`
- `'chat/room'` → `Live::Chat::Room`
- `'admin/dashboard'` → `Live::Admin::Dashboard`

### Default Values

Default values are only applied when the component is first created. If the parent component re-renders and passes the same defaults again, the component's current state is left untouched:

```erb
<%# First render: count starts at 10 %>
<%= live('counter', id: 'my-counter', count: 10) %>

<%# Parent re-renders (e.g. a reactive variable changed): count keeps its current value, not reset to 10 %>
<%= live('counter', id: 'my-counter', count: 10) %>
```

A Turbo visit, frame navigation or stream action that renders the component with *different* defaults is the exception: the component, and the children it renders, are built again from the new defaults. See [Subscription Persistence](/guide/architecture#subscription-persistence).

A child its parent stops rendering is destroyed, and rendering it again later builds it anew from the defaults passed then. One that another component renders in the same update, such as a card moved from one list to another, keeps its instance and its state.

Passing a reactive value, an element of one, or a collection built from one keeps its change tracking, so the child's changes re-render the parent too. When the parent re-renders the `live(...)` call after changing that value in place, the child re-renders with it. See [Accessing Reactive Variables in Views](/guide/reactive-variables#accessing-reactive-variables-in-views).

When the parent re-renders the `live(...)` call and nothing changed for the child, the child isn't rendered: the page keeps it as it is and its render callbacks don't run. See [When a Parent Renders a Child](/guide/lifecycle-callbacks#when-a-parent-renders-a-child).

In a `.live.erb` loop whose body is only a `live(...)` call, each row is keyed by the child's live id, so adding, removing or reordering children sends only row ops and the new children's renders. See [Row Keys](/guide/partial-rendering#row-keys).

## `live_cable_identity_tag`

Renders a `<meta name="live-cable-identity">` tag carrying a digest of who the
page was rendered for. Put it in your layout's `<head>`, passing what your
connection's `connect` identifies by:

```erb
<%= live_cable_identity_tag(current_user) %>
```

When a Turbo visit brings a different digest - after a sign-in, sign-out or
impersonation - the client reopens its socket, so components act for the new
session. It opens one the server [refused](/guide/architecture#a-refused-socket)
too. Until the new session's renders arrive, each component shows what the new
page rendered for it, never what the previous session was last sent. Records
are identified by their GlobalID, anything else by `to_s`; the digest is keyed
with `secret_key_base` and never reveals the values. See
[Sign-in, Sign-out and Revocation](/guide/architecture#sign-in-sign-out-and-revocation).

## `live_stream_for`

Renders a [collection stream](/guide/collection-streams) declared with
[`stream`](/api/component#stream-name-initial-nil-dom-id-nil-limit-nil-keep-nil), as the
only content of an element, which gets a [`live-stream`](#live-stream) attribute
naming the stream. The block renders one row, and its parameter is the row:

```erb
<ul class="messages">
  <%= live_stream_for :messages do |message| %>
    <li class="message"><%= message.body %></li>
  <% end %>
</ul>
```

It is compiled into `.live.erb` templates and the live partials they render,
inside the template's root element. The template fails to compile, with the
file, the line and the fix, when:

- it isn't an output tag, its name isn't a Symbol literal, or its `do` block
  doesn't take exactly one parameter;
- its element holds anything else, has a `live-stream` that is dynamic or names
  another stream, or is a `<table>`, a `<p>`, or inside `<svg>` or `<math>`;
- it is inside a loop, a block helper, `begin`/`rescue`, or a block the
  compiler renders as HTML;
- the template renders the stream twice;
- the row doesn't render exactly one element, has a static `id`, or reads a
  template local, renders a live component or calls `content_for`.

The row's element gets the row's key as its `id`, unless it sets one that reads
only the row. Called from an `.html.erb` view, a plain partial or a helper,
`live_stream_for` raises `LiveCable::Error`. See
[The Template](/guide/collection-streams#the-template).

## Component Rendering

Component partials must start with a root element. LiveCable automatically injects the required attributes (`live-id`, `live-component`, `live-actions`, and `live-defaults`) into your root element and transforms them into Stimulus attributes.

### Basic Template Structure

```erb
<%# app/views/live/counter.html.live.erb %>
<div>
  <h2>Counter: <%= count %></h2>
  <button live-action="increment">+</button>
  <button live-action="decrement">-</button>
</div>
```

The root `<div>` will automatically receive:
- `live-id` - The component's unique ID
- `live-component` - The component class string
- `live-actions` - JSON array of whitelisted actions
- `live-defaults` - Default values as JSON, signed so the client can't alter them but readable by anyone viewing the page (on first render only)

These attributes are then transformed by the DOM observer into Stimulus data attributes before the component connects.

### Adding Custom Attributes

You can add any HTML attributes to your root element:

```erb
<div class="card p-4 shadow-lg" data-controller="dropdown">
  <h2>Counter: <%= count %></h2>
</div>
```

### Multiple Stimulus Controllers

The LiveCable Stimulus controller is automatically added. You can combine it with other controllers:

```erb
<div data-controller="sortable dropdown">
  <%# This will have data-controller="live sortable dropdown" after transformation %>
  <ul>
    <% items.each do |item| %>
      <li><span class="drag-handle">⋮</span> <%= item.name %></li>
    <% end %>
  </ul>
</div>
```

## Template Variables

### Accessing Reactive Variables

Reactive variables are automatically available as local variables in your component templates, `.live.erb` and `.html.erb` alike:

```erb
<div>
  <p>Count: <%= count %></p>
  <p>Message: <%= message %></p>
  <p>Items: <%= items.size %></p>
</div>
```

They are Ruby locals, so a tag can reassign one (`<% items = items.sort %>`, `<% count += 1 %>`), and the tags after it see the new value. Reassigning the local doesn't change the reactive variable. See [Locals Follow Ruby's Scopes](/guide/partial-rendering#locals-follow-ruby-s-scopes).

### `local_assigns`

`local_assigns` is a Hash of the template's locals as the template started: every reactive variable, `shared` variable and connection identifier, and `component`.

```erb
<% count += 10 %>
<p><%= count %> (was <%= local_assigns[:count] %>)</p>
<p><%= local_assigns.fetch(:filter, 'all') %></p>
```

In a live partial, `local_assigns` holds the locals passed at the call site instead.

### Accessing Connection Identifiers

Connection identifiers (like `current_user`) are also available:

```erb
<div>
  <p>Welcome, <%= current_user.name %></p>
</div>
```

### The `component` Local

The `component` variable gives you access to the component instance itself:

```erb
<div>
  <p>Component ID: <%= component.live_id %></p>
  <p>Component class: <%= component.class.name %></p>
</div>
```

You can use `component` to call methods for memory-efficient data fetching. See the [`component` local section](/guide/reactive-variables#the-component-local) in the reactive variables guide.

## HTML Attributes Reference

### `live-ignore`

Prevents LiveCable from updating an element and its children during re-renders.

**Usage:**
```erb
<div live-ignore>
  <%# This content won't be updated by LiveCable %>
  <iframe src="https://example.com"></iframe>
</div>
```

**Use cases:**
- Embedding iframes or third-party widgets
- Preserving manually manipulated DOM
- Preventing updates to specific sections
- Keeping a `<turbo-frame>` that Turbo navigates

A render morphs the component from the HTML the server rendered, all of it unless it only [patched rows in place](/guide/partial-rendering#patching-rows-in-place), so markup other code changed inside it goes back to the server's on a later render, even one that changes nothing near it. That includes a Turbo Frame: after a link inside a `<turbo-frame>` the component renders loads new content into it, the next render puts the template's original frame back. Put `live-ignore` on the frame, or render it outside the component.

A component rendered inside another doesn't need `live-ignore`. The parent's render holds a placeholder where the child goes, and LiveCable fills it with the child's own latest render, so a parent's re-render shows each child as the child last rendered.

### `live-key`

Identifies a row of a list, so a row that moves keeps its element, along with
its focus and what the user typed:

```erb
<ul>
  <% items.each do |item| %>
    <li live-key="<%= item.id %>"><%= item.name %></li>
  <% end %>
</ul>
```

An `id` works too. [Collection stream](/guide/collection-streams) rows and
loops of `live(...)` calls are keyed for you. See
[Row Keys](/guide/partial-rendering#row-keys) for what a key may be and what it
saves.

### `live-stream`

Marks the element that holds a collection stream's rows, so the page can find
them. LiveCable adds it to the element around a
[`live_stream_for`](#live-stream-for) call, so you don't need to write it:

```erb
<tbody>
  <%= live_stream_for :entries do |entry| %>
    <tr><td><%= entry.description %></td></tr>
  <% end %>
</tbody>
```

This renders `<tbody live-stream="entries">`. If you do write it, its value must
be the stream's name, written statically. The attribute is reserved: an element
with `live-stream` and no `live_stream_for` fails to compile.

## Custom Attributes Reference

LiveCable provides several custom HTML attributes. `live-action`, `live-form`, `live-visible`, `live-reactive`, `live-value-*` and `live-debounce` are transformed into Stimulus attributes; `live-confirm`, `live-focus`, `live-disable-with` and `live-loading` stay as they are and are read or set by LiveCable.

### `live-action`

Triggers a component action when an event occurs.

**Syntax:**
- `live-action="action_name"` - Uses default event
- `live-action="event->action_name"` - Custom event
- `live-action="event1->action1 event2->action2"` - Multiple actions

**Example:**
```erb
<button live-action="increment">+</button>
<button live-action="mouseover->highlight">Hover</button>
```

### `live-form`

Serializes and submits a form to a component action.

**Syntax:**
- `live-form="action_name"` - Uses submit event
- `live-form="event->action_name"` - Custom event

**Example:**
```erb
<form live-form="save">
  <input type="text" name="title">
  <button type="submit">Save</button>
</form>
```

### `live-reactive`

Updates a reactive variable when an input changes. The input's `name` must be a reactive variable declared with `writable: true`.

A checkbox sends `true` or `false`, a `<select multiple>` an Array of the selected values, and anything else its `value` as a String. See [The `live-reactive` Attribute](/guide/actions-events#the-live-reactive-attribute).

**Syntax:**
- `live-reactive` - Uses default event (input)
- `live-reactive="event"` - Custom event

**Example:**
```erb
<input type="text" name="search" live-reactive>
<input type="text" name="query" live-reactive="keydown">
<input type="checkbox" name="notify" live-reactive <%= 'checked' if notify %>>
```

### `live-value-*`

Passes parameters to the actions of a `live-action` or `live-form` element. On a form they are sent along with its fields. A dashed name arrives in snake case: `live-value-item-id` is `params[:item_id]`.

**Syntax:** `live-value-param-name="value"`

**Example:**
```erb
<button live-action="delete" live-value-id="<%= item.id %>">Delete</button>
<form live-form="rename" live-value-id="<%= item.id %>">
  <input type="text" name="title">
</form>
```

The action gets the value as the string written in the attribute, with no type conversion. `live-value-id="123"` becomes `data-live-id-param='"123"'`, a JSON string, so Stimulus's JSON typecasting can't turn `"1.50"` into `1.5` or round a long id.

### `live-debounce`

Adds debouncing to reactive/form updates.

**Syntax:** `live-debounce="milliseconds"`

**Example:**
```erb
<input type="text" name="search" live-reactive live-debounce="300">
```

For complete documentation, see [Actions & Events](/guide/actions-events).

### `live-confirm`

Asks the user before a `live-action` or `live-form` sends anything. It goes on the element with the action, on the form, or on one of its submit buttons, whose question is asked instead of the form's. A blank value asks nothing.

**Syntax:** `live-confirm="question"`

**Example:**
```erb
<button live-action="delete" live-confirm="Delete this item?">Delete</button>
```

See [Asking First with `live-confirm`](/guide/actions-events#asking-first-with-live-confirm).

### `live-focus`

Focuses the element when the reply to the component's own message adds it to the page.

**Syntax:** `live-focus`

**Example:**
```erb
<% if editing %>
  <input name="title" value="<%= title %>" live-focus>
<% end %>
```

See [Moving Focus with `live-focus`](/guide/actions-events#moving-focus-with-live-focus).

### `live-visible`

Calls an action when the element scrolls into view, for a list that loads more as its end is reached.

**Syntax:** `live-visible="action_name"`

**Example:**
```erb
<% if more? %>
  <p live-visible="load_more">Loading more…</p>
<% end %>
```

See [Loading More on Scroll with `live-visible`](/guide/actions-events#loading-more-on-scroll-with-live-visible).

### `live-disable-with`

Disables an element while the message it triggers waits for a reply; inside a `live-form`, while the form's submission does. A value also replaces the element's label for that time: a button's text, or an `<input type="submit">`'s value. `live-reactive` inputs are never disabled.

**Syntax:**
- `live-disable-with` - Disable only
- `live-disable-with="text"` - Disable and swap the label

**Example:**
```erb
<button live-action="checkout" live-disable-with="Processing...">Checkout</button>

<form live-form="save">
  <button type="submit" live-disable-with>Save</button>
</form>
```

See [The `live-disable-with` Attribute](/guide/loading-states#the-live-disable-with-attribute).

### `live-loading`

Set by LiveCable, not written in templates. While a message waits for a reply, the component's root element and the element that sent it carry `live-loading`, so CSS can style the pending state.

**Example:**
```css
button[live-loading] {
  opacity: 0.5;
}
```

See [The `live-loading` Attribute](/guide/loading-states#the-live-loading-attribute).

## Next Steps

- [Component API](/api/component)
- [Configuration](/api/configuration)
- [Learn about components](/guide/components)
- [Learn about actions](/guide/actions-events)
