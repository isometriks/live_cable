# LiveCable

LiveCable is a Phoenix LiveView-style live component system for Ruby on Rails that tracks state server-side and allows
you to call actions from the frontend using Stimulus with a React style state management API.

**Full documentation: [livecable.io](https://livecable.io)** | **Sandbox app: [live_cable_app](https://github.com/isometriks/live_cable_app)**

## Features

- **Server-side state management**: Component state is maintained on the server using ActionCable
- **Reactive variables**: Automatic UI updates when state changes with smart change tracking
- **Automatic change detection**: Arrays, Hashes, and ActiveRecord models automatically trigger updates when mutated
- **Action dispatch**: Call server-side methods from the frontend
- **Collection streams**: Add, update and remove single rows of a list without re-rendering it or keeping it on the server
- **Lifecycle hooks**: Hook into component lifecycle events
- **Stimulus integration**: Seamless integration with Stimulus controllers and blessings API

## Installation

Add this line to your application's Gemfile:

```ruby
gem 'live_cable'
```

And then execute:

```bash
bundle install
```

## Configuration

There is nothing to configure on the cable side. LiveCable attaches itself to
`ActionCable::Connection::Base`, so your `ApplicationCable::Connection` stays as
it is, with whatever `identified_by` it declares or none at all. LiveCable needs
no identifiers of its own.

If you followed an earlier version of this guide, remove the
`identified_by :live_connection` line and the `connect` override that went with
it. Remove both at once, since either one on its own breaks every connection.
Together they keep working, but they make a per-socket object part of the
connection's identity, which stops `ActionCable.server.remote_connections` from
ever finding your users' sockets. See the
[architecture guide](https://livecable.io/guide/architecture#sign-in-sign-out-and-revocation)
for what to do about sockets when a user signs in or out.

## JavaScript Setup

LiveCable works with both **importmap-rails** (default for Rails 7+) and **JavaScript bundlers** (esbuild, Vite, webpack, Rollup via jsbundling-rails or vite_ruby).

### Using importmap-rails (default)

The gem automatically pins all necessary modules when you install it. No additional setup is needed.

### Using a JavaScript bundler (yarn/npm)

Install the npm package:

```bash
yarn add @isometriks/live_cable
# or
npm install @isometriks/live_cable
```

This will also install the required peer dependencies (`@rails/actioncable`, `@hotwired/stimulus`, and `morphdom`).

### Register the LiveController

Register the `LiveController` in your Stimulus application (`app/javascript/controllers/application.js`). The imports are the same regardless of whether you use importmap or a bundler:

```javascript
import { Application } from "@hotwired/stimulus"
import LiveController from "@isometriks/live_cable/controller"
import "@isometriks/live_cable"  // Automatically starts DOM observer

const application = Application.start()
application.register("live", LiveController)
```

The `live_cable` import automatically starts a DOM observer that watches for LiveCable components and transforms custom attributes (`live-action`, `live-form`, `live-reactive`, etc.) into Stimulus attributes.

### 2. Enable LiveCable Blessing (Optional)

If you want to call LiveCable actions from your own Stimulus controllers, add the LiveCable blessing:

```javascript
import { Application, Controller } from "@hotwired/stimulus"
import LiveController from "@isometriks/live_cable/controller"
import LiveCableBlessing from "@isometriks/live_cable/blessing"
import "@isometriks/live_cable"  // Automatically starts DOM observer

// Enable the blessing for all controllers
Controller.blessings = [
  ...Controller.blessings,
  LiveCableBlessing
]

const application = Application.start()
application.register("live", LiveController)
```

This adds the `liveCableAction(action, params)` method to all your Stimulus controllers:

```javascript
// In your custom controller
export default class extends Controller {
  submit() {
    // Dispatch an action to the LiveCable component
    this.liveCableAction('save', {
      title: this.titleTarget.value
    })
  }
}
```

The action will be dispatched as a DOM event that bubbles up to the nearest LiveCable component. This is useful when you need to trigger LiveCable actions from custom controllers or third-party integrations.

## Subscription Persistence

LiveCable's subscription manager keeps subscriptions alive when a Stimulus controller disconnects and reconnects within the same page — for example when a parent component re-renders and morphs its children, or when a sortable list reorders its items. The subscription is only destroyed when the parent component does another render cycle and sees that the child is no longer rendered.

### Benefits

- **Reduced WebSocket churn**: No reconnection overhead during within-page Stimulus reconnects
- **No race conditions**: Avoids issues from rapid connect/disconnect cycles
- **Better performance**: Eliminates unnecessary subscription setup/teardown

### Turbo Drive

The underlying WebSocket connection stays open across Turbo Drive page navigations. When navigating to a new page, LiveCable closes subscriptions for components that do not appear on the new page and removes their server-side instances. Components that appear on both pages — such as a persistent nav widget — keep their subscriptions and server-side state untouched, along with the components they render inline. If the new page renders such a component with different defaults, it is built again from those, and so are the components it renders inline. A Turbo Frame render or Turbo Stream action that takes a component off the page closes its subscription too. A Turbo morph (a morphing page refresh or a stream action with `method: :morph`) leaves a live component as it is when the new markup renders it with the same defaults, and replaces it otherwise.

If your sockets are authenticated, put `live_cable_identity_tag(current_user)` in your layout's `<head>`: when a sign-in, sign-out or impersonation changes who the page is for, the client reopens its socket so components act for the new session. See [Sign-in, Sign-out and Revocation](https://livecable.io/guide/architecture#sign-in-sign-out-and-revocation).

LiveCable automatically adds `<meta name="turbo-cache-control" content="no-cache">` to pages that contain live components, including those added later by a Turbo Frame or Turbo Stream, preventing Turbo from restoring a stale cached snapshot on back/forward navigation. If you need to override this — for example to set `no-store` — add your own `turbo-cache-control` meta tag and LiveCable will leave it alone.

### Automatic Management

Subscription persistence is handled automatically. Components are identified by their `live_id`, and the
subscription manager ensures each component has exactly one active subscription at any time.

When the server sends a `destroy` status, the subscription is removed from the client side and the server side
channel is destroyed and unsubscribed.

## Lifecycle Callbacks

Note on component location and namespacing:

- Live components must be defined inside the `Live::` module so they can be safely loaded from a string name.
- We recommend placing component classes under `app/live/` (so `Live::Counter` maps to `app/live/counter.rb`).
- Corresponding views should live under `app/views/live/...` (e.g. `app/views/live/counter.html.live.erb`).
- When rendering a component from a view, pass the underscored name without the `Live` prefix, e.g. `'counter'` (which camelizes to `Live::Counter`) or `'chat/message'` (`Live::Chat::Message`).

LiveCable uses `ActiveModel::Callbacks` to provide lifecycle callbacks that you can hook into at different stages of a component's lifecycle.

### Available Callbacks

- **`before_connect`** / **`after_connect`**: Called when the component is first subscribed to the channel. Use `after_connect` for initializing timers, subscribing to external services, or loading additional data. A `before_connect` that throws `:abort` refuses the component: it stays on the page as rendered, with the `refused` status, and takes no messages. See [Lifecycle Callbacks](https://livecable.io/guide/lifecycle-callbacks).

- **`before_disconnect`** / **`after_disconnect`**: Called when the component is unsubscribed from the channel. Use `before_disconnect` for cleanup: stop timers, unsubscribe from external services, or save state before disconnection.

- **`before_render`** / **`after_render`**: Called before and after each render and broadcast, including the initial render and each time a parent renders the component as a child, but not during the HTTP prerender. Use `before_render` for preparing data, performing calculations, or validating state. Use `after_render` for triggering side effects or cleanup once the component has rendered.

- **`before_dispatch`**: Called before each action and `live-reactive` write the client sends, and nothing else. Use it to re-check authorization on every message; `throw :abort` skips the message. See [Authorizing Every Message](https://livecable.io/guide/architecture#authorizing-every-message).

### Registering Callbacks

Use standard ActiveModel callback syntax to register your callbacks:

```ruby
module Live
  class ChatRoom < LiveCable::Component
    reactive :messages, -> { [] }

    after_render :log_render_time

    actions :add_message

    def add_message(params)
      messages << { text: params[:text], timestamp: Time.current }
    end

    private

    def log_render_time
      Rails.logger.info "Rendered at #{Time.current}"
    end
  end
end
```

You can also use callbacks with conditionals:

```ruby
module Live
  class Dashboard < LiveCable::Component
    before_connect :authenticate_user, if: :requires_auth?
    after_render :track_analytics, unless: :development_mode?

    private

    def requires_auth?
      # Your auth logic
    end

    def development_mode?
      Rails.env.development?
    end
  end
end
```

### Callback Execution Order

When a component is subscribed:
1. Component is instantiated
2. The component is attached to its channel, so connection identifiers such as `current_user` are available
3. `before_connect` callbacks are called; one that throws `:abort` refuses the component
4. `after_connect` callbacks are called
5. `before_render` callbacks are called
6. Component is rendered and broadcast
7. `after_render` callbacks are called

On subsequent updates (action calls, reactive variable changes):
1. For a message from the client, `before_dispatch` callbacks are called
2. State changes occur
3. `before_render` callbacks are called
4. Component is rendered and broadcast
5. `after_render` callbacks are called

When a connected parent renders a child, as part of the parent's broadcast:
1. `before_render` callbacks are called on the child
2. The child is rendered into the parent's output
3. `after_render` callbacks are called on the child

The first time this happens the child hasn't connected yet, so these run before its connect callbacks, without `current_user` or other connection identifiers. See [When a Parent Renders a Child](https://livecable.io/guide/lifecycle-callbacks#when-a-parent-renders-a-child).

When a component is unsubscribed:
1. `before_disconnect` callbacks are called
2. Connection is cleaned up and streams are stopped
3. `after_disconnect` callbacks are called
4. Component is cleaned up

## Generators

LiveCable includes a Rails generator to quickly scaffold components:

```bash
# Basic component
bin/rails generate live_cable:component counter

# With reactive variables and actions
bin/rails generate live_cable:component counter --reactive count:integer step:integer --actions increment decrement

# Compound component
bin/rails generate live_cable:component wizard --compound

# Namespaced component
bin/rails generate live_cable:component chat/message --reactive body:string
```

Supported reactive variable types: `integer`, `string`, `boolean`, `array`, `hash` (defaults to `nil` if omitted).

## Basic Usage

### 1. Create a Component

```ruby
# app/live/counter.rb
module Live
  class Counter < LiveCable::Component
    reactive :count, -> { 0 }

    actions :increment, :decrement

    def increment
      self.count += 1
    end

    def decrement
      self.count -= 1
    end
  end
end
```

### 2. Create a Template

Component templates should start with a root element. LiveCable will automatically add the necessary attributes to wire up the component:

```erb
<%# app/views/live/counter.html.erb %>
<div>
  <h2>Counter: <%= count %></h2>
  <button live-action="increment">+</button>
  <button live-action="decrement">-</button>
</div>
```

LiveCable automatically injects the required attributes (`live-id`, `live-component`, `live-actions`, and `live-defaults`) into your root element and transforms them into Stimulus attributes.

#### Optimized Rendering with `.live.erb`

For better performance, you should use `.html.live.erb` templates instead of `.html.erb`. These templates use the Herb templating engine to parse your template and send only the updated parts over the wire, rather than the full HTML on every render. The template stays the same; only its extension changes:

```erb
<%# app/views/live/counter.html.live.erb %>
<div>
  <h2>Counter: <%= count %></h2>
  <button live-action="increment">+</button>
  <button live-action="decrement">-</button>
</div>
```

**Important notes about `.live.erb` files:**
- They should only be used for component templates, not for regular Rails views
- They return a special partial object that tracks static and dynamic parts, not a string
- They're optional—`.html.erb` files, and other templating systems will work, but they will send full template diffs on changes.
- When a `.live.erb` template is first rendered, LiveCable sends the full template and tracks which parts are static
- On subsequent renders, only the changed dynamic parts are sent to the client
- This can significantly reduce bandwidth and improve performance for frequently updating components

**Performance tip:** A control block such as `<% if condition %>` re-runs on the server as a unit whenever anything inside it reads a changed value, though only the values that changed are sent. Toggling a class instead, `<div class="<%= 'hidden' unless condition %>">`, keeps large content in parts of its own that re-run only when what they read changes. See [Partial Rendering](https://livecable.io/guide/partial-rendering).

##### How Smart Re-rendering Works

LiveCable uses **Herb** (an ERB parser) and **Prism** (a Ruby parser) to analyze your `.live.erb` templates at compile time and determine which parts need to be re-rendered when reactive variables change.

**Template Parsing and Dependency Analysis:**

When a `.live.erb` template is compiled, LiveCable:

1. **Splits the template into parts**: Herb parses the template and identifies static text, Ruby code blocks (`<% ... %>`), and expressions (`<%= ... %>`)

2. **Analyzes each dynamic part with Prism**: For every Ruby code block and expression, Prism parses the Ruby code into an Abstract Syntax Tree (AST)

3. **Tracks dependencies**: A `DependencyVisitor` walks the AST to identify:
   - **Reactive variable reads**: Direct references to reactive variables (e.g., `count`, `step`)
   - **Component method calls**: Methods called on the component (e.g., `component.products`, `total_price`)
   - **Local variable dependencies**: Local variables defined in one part and used in another

4. **Builds metadata**: Each dynamic part gets metadata about what it depends on:
   ```ruby
   {
     component_dependencies: [:count, :step],      # Reactive vars this part reads
     component_method_calls: [:products],          # Methods called on component
     local_dependencies: [:user],                  # Locals from previous parts
     defines_locals: [:total]                      # Locals this part defines
   }
   ```

**Method Dependency Expansion:**

For component methods, LiveCable goes deeper by analyzing the method implementation itself:

```ruby
# Component class
def total_price
  items.sum { |item| item.price * item.quantity }
end
```

The `MethodAnalyzer` uses Prism to parse the component's source file and build a dependency graph:
- `total_price` method reads the `items` reactive variable
- When `items` changes, any template part calling `component.total_price` is re-rendered

This analysis is done once and cached, creating a transitive dependency map for all component methods.

**Runtime Re-rendering Decision:**

When a reactive variable changes (e.g., `self.count = 5`), LiveCable:

1. **Receives change notification**: The change tracking system reports which variables changed (e.g., `[:count]`)

2. **Evaluates each template part**: For each dynamic part, the `PartialRenderer` checks:
   ```ruby
   should_skip_part?(changes, component_dependencies, component_method_calls, local_dependencies)
   ```

3. **Expands method dependencies**: If the part calls `component.products`, the method analyzer expands this to find which reactive variables `products` depends on

4. **Makes the skip decision**:
   - **Skip** if none of the part's dependencies changed
   - **Render** if any component dependency, method dependency, or local dependency changed
   - **Always render** a part that assigns a top-level local a later tag reads, even inside an `if`, so that tag gets the current value
   - **Always render** on initial render (`:all`) or template switches (`:dynamic`)

5. **Returns selective updates**: Only the parts that need updating are rendered and sent to the client as an array (a control block's part is sent as its values, or a diff of them; see [Partial Rendering](https://livecable.io/guide/partial-rendering)):
   ```ruby
   [nil, nil, "<span>5</span>", nil, "<button>Reset</button>"]
   #  ^    ^   └─ changed      ^    └─ changed
   #  |    └─ skipped          └─ skipped
   #  └─ skipped
   ```

**Example: Counter Template Analysis**

Given this template:
```erb
<div>
  <h2>Counter: <%= count %></h2>
  <button live-action="increment">+ <%= step %></button>
  <button live-action="reset">Reset</button>
  <input name="step" value="<%= step %>" live-reactive>
</div>
```

LiveCable analyzes and tracks:
- `<h2>Counter: <%= count %></h2>` depends on `count`
- `<button>+ <%= step %></button>` depends on `step`
- `<button>Reset</button>` is static (never changes)
- `<input value="<%= step %>">` depends on `step`

When `count` changes: Only the `<h2>` element is re-rendered and sent to the client.

When `step` changes: Both the button label and input value are re-rendered and sent.

The `Reset` button is never re-rendered since it contains no dynamic content.

**Local Variable Tracking:**

Templates can define local variables that are used in later parts:

```erb
<% user = component.owner %>
<% total = component.calculate_total %>

<div>Welcome <%= user.name %></div>
<div>Total: <%= total %></div>
```

LiveCable tracks:
- The `<% %>` tags that assign `user` and `total` always run, so the locals are always current
- The `<div>`s that read `user` and `total` depend on those locals, so they re-render whenever the component renders

For anything costly, prefer a component method: methods are tracked by the reactive variables they read. A local assigned inside a block exists only inside it, as in Ruby.

**Performance Benefits:**

This intelligent analysis provides significant performance improvements:

- **Reduced bandwidth**: Only changed HTML fragments are sent over WebSocket
- **Faster rendering**: Server only executes code for parts that changed
- **Small updates**: The client receives the parts that changed, and for a control block only the values that changed, or row operations for a keyed loop
- **Efficient method calls**: Component methods are only called if their dependencies changed
- **Cache-friendly**: Dependency analysis happens once at compile time, not on every render

### 3. Use in Your View

Render components using the `live` helper method:

```erb
<%# Simple usage %>
<%= live('counter', id: 'my-counter') %>

<%# With default values %>
<%= live('counter', id: 'my-counter', count: 10, step: 5) %>
```

The `live` helper automatically:
- Creates component instances with unique IDs
- Wraps the component in proper Stimulus controller attributes
- Passes default values to reactive variables
- Reuses a child's instance across its parent's renders

A top-level component's defaults are signed into the page as JSON and sent back when it connects. Pass JSON-native values such as an id: a Symbol or a nested hash key arrives as a String, and a record or any other object that isn't JSON-native raises an `ArgumentError`. They're signed, not encrypted, so anyone viewing the page can read them; never pass a secret. See [Writable Variables and Defaults](https://livecable.io/guide/architecture#writable-variables-and-defaults).

Over the socket, a component renders on a request made from the socket's own, for the page it is on: `*_url` helpers, `params`, `current_page?` and authenticity tokens work as on the page, but authorize from the session, not from `params`. See [Rendering Over the Socket](https://livecable.io/guide/components#rendering-over-the-socket).

If you already have a component instance, use `render` directly:

```erb
<%
  @counter = Live::Counter.new('my-counter', count: 10)
%>
<%= render(@counter) %>
```

## Reactive Variables

Reactive variables automatically trigger re-renders when changed. Define them with default values using lambdas:

```ruby
module Live
  class ShoppingCart < LiveCable::Component
    reactive :items, -> { [] }
    reactive :discount_code, -> { nil }, writable: true
    reactive :total, -> { 0.0 }

    actions :add_item, :remove_item, :apply_discount

    def add_item(params)
      items << { id: params[:id], name: params[:name], price: params[:price].to_f }
      calculate_total
    end

    def remove_item(params)
      items.reject! { |item| item[:id] == params[:id] }
      calculate_total
    end

    def apply_discount(params)
      self.discount_code = params[:code]
      calculate_total
    end

    private

    def calculate_total
      subtotal = items.sum { |item| item[:price] }
      discount = discount_code ? apply_discount_rate(subtotal) : 0
      self.total = subtotal - discount
    end

    def apply_discount_rate(subtotal)
      discount_code == "SAVE10" ? subtotal * 0.1 : 0
    end
  end
end
```

## Automatic Change Tracking

LiveCable automatically tracks changes to reactive variables containing Arrays, Hashes, and ActiveRecord models. You can mutate these objects directly without manual re-assignment:

```ruby
module Live
  class TaskManager < LiveCable::Component
    reactive :tasks, -> { [] }
    reactive :settings, -> { {} }
    reactive :project, ->(c) { Project.find_by(id: c.defaults[:project_id]) }

    actions :add_task, :update_setting, :update_project_name

    # Arrays - direct mutation triggers re-render
    def add_task(params)
      tasks << { title: params[:title], completed: false }
    end

    # Hashes - direct mutation triggers re-render
    def update_setting(params)
      settings[params[:key]] = params[:value]
    end

    # ActiveRecord - direct mutation triggers re-render
    def update_project_name(params)
      project.name = params[:name]
    end
  end
end
```

In component code a model is the record itself. Arrays and Hashes are change-tracking wrappers once the component is connected, and plain values during the HTTP prerender. `case`, `is_a?(Hash)`, `where(hash)` and bind values in a string condition (`where('id IN (?)', ids)`) need the plain value, so pass `tasks.to_a`, `settings.to_h` or `LiveCable::Delegator.unwrap(filters)`, which work in both cases. Templates get the plain value already (`component.tasks` still returns the wrapper). Passing a reactive value, an element of one, or a collection built from one to a child with `live(...)` keeps its change tracking, so the child's changes re-render the parent too.

### Nested Structures

Change tracking works recursively through nested structures:

```ruby
module Live
  class Organization < LiveCable::Component
    reactive :data, -> { { teams: [{ name: 'Engineering', members: [] }] } }

    actions :add_member

    def add_member(params)
      # Deeply nested mutation - automatically triggers re-render
      data[:teams].first[:members] << params[:name]
    end
  end
end
```

### How It Works

When you store an Array, Hash, or ActiveRecord model in a reactive variable:

1. **Automatic Wrapping**: LiveCable wraps an Array or Hash in a transparent Delegator; a model is stored as the record itself
2. **Observer Attachment**: An Observer is attached to track mutations
3. **Change Detection**: When you call mutating methods (`<<`, `[]=`, `update`, etc.), the Observer is notified
4. **Smart Re-rendering**: Only components with changed variables are re-rendered

This means you can write natural Ruby code without worrying about triggering updates:

```ruby
# These all work and trigger updates automatically:
tags << 'ruby'
tags.concat(%w[rails rspec])
settings[:theme] = 'dark'
user.update(name: 'Jane')
```

### Primitives (Strings, Numbers, etc.)

Primitive values (String, Integer, Float, Boolean, Symbol) cannot be mutated in place, so you must reassign them:

```ruby
reactive :count, -> { 0 }
reactive :name, -> { "" }

# ✅ This works (reassignment)
self.count = count + 1
self.name = "John"

# ❌ This won't trigger updates (mutation, but primitives are immutable)
self.count.+(1)
self.name.concat("Doe")
```

For more details on the change tracking architecture, see the [architecture guide](https://livecable.io/guide/architecture).

A method that runs a query depends on nothing dependency tracking can see, so it doesn't re-render when the rows change. `reactive_query :entries, -> { Entry.where(spent_on: day) }` declares a query whose result re-renders when it changes, without holding the rows between renders, and `refresh(:entries)` re-runs it from a `stream_from` callback. See [Query-Backed State](https://livecable.io/guide/reactive-variables#query-backed-state).

## Shared Variables

Shared variables allow multiple components on the same connection to access the same state. There are two types:

### Shared Reactive Variables

Shared reactive variables trigger re-renders on **all** components that use them:

```ruby
module Live
  class ChatMessage < LiveCable::Component
    reactive :messages, -> { [] }, shared: true
    reactive :username, -> { "Guest" }

    actions :send_message

    def send_message(params)
      messages << { user: username, text: params[:text], time: Time.current }
    end
  end
end
```

When any component updates `messages`, all components using this shared reactive variable will re-render.

### Shared Non-Reactive Variables

Use `shared` (without `reactive`) when you need to share state but don't want updates to trigger re-renders in the component that doesn't display that data:

```ruby
module Live
  class FilterPanel < LiveCable::Component
    shared :cart_items, -> { [] }  # Access cart but don't re-render on cart changes
    reactive :filter, -> { "all" }

    actions :update_filter

    def update_filter(params)
      self.filter = params[:filter]
      # Can read cart_items.length but changing cart elsewhere won't re-render this
    end
  end
end

module Live
  class CartDisplay < LiveCable::Component
    reactive :cart_items, -> { [] }, shared: true  # Re-renders on cart changes

    actions :add_to_cart

    def add_to_cart(params)
      cart_items << params[:item]
      # CartDisplay re-renders, but FilterPanel does not
    end
  end
end
```

**Use case**: FilterPanel can read the cart to show item count in a badge, but doesn't need to re-render every time an item is added—only when the filter changes. Whenever FilterPanel re-renders for its own reasons, parts that read `cart_items` (directly or through a method) re-render too, so the badge picks up the latest count.

## Action Whitelisting

For security, explicitly declare which actions can be called from the frontend:

```ruby
module Live
  class Secure < LiveCable::Component
    actions :safe_action, :another_safe_action

    def safe_action
      # This can be called from the frontend
    end

    def another_safe_action(params)
      # This can also be called with parameters
    end

    private

    def internal_method
      # This cannot be called from the frontend
    end
  end
end
```

**Note on `params` argument**: The `params` argument is optional. Action methods only receive `params` if you declare the argument in the method signature:

```ruby
# These are both valid:
def increment
  self.count += 1  # No params needed
end

def add_todo(params)
  todos << params[:text]  # Params are used
end
```

If you don't need parameters from the frontend, simply omit the `params` argument from your method definition.

## Writable Reactive Variables

By default, reactive variables are **read-only from the client**. This prevents users from manipulating the DOM (e.g., via browser dev tools) to update variables that were never intended to be client-settable, such as a `user_id` or `total_price`.

To allow a reactive variable to be updated from the client via `live-reactive`, mark it as `writable:`:

```ruby
module Live
  class Counter < LiveCable::Component
    reactive :count, -> { 0 }                       # Server-only, cannot be set from the client
    reactive :step, -> { 1 }, writable: true         # Can be updated via live-reactive inputs

    actions :increment

    def increment
      self.count += step.to_i
    end
  end
end
```

If a client attempts to update a non-writable variable (e.g., by changing an input's `name` attribute in the browser), the server will reject the update and raise an error.

The `writable:` option works with all reactive variable types:

```ruby
reactive :filter, -> { "all" }, writable: true                  # Writable local variable
reactive :search, -> { "" }, shared: true, writable: true       # Writable shared variable
```

A shared variable is writable from the client only if every component class that shares the name declares it `writable: true`, since the client chooses which components it subscribes to.

### Working with ActionController::Parameters

The `params` argument is an `ActionController::Parameters` instance, which means you can use strong parameters and all the standard Rails parameter handling methods:

```ruby
module Live
  class UserProfile < LiveCable::Component
    reactive :user, ->(component) { User.find(component.defaults[:user_id]) }
    reactive :errors, -> { {} }

    actions :update_profile

    def update_profile(params)
      # Use params.expect (Rails 8+) or params.require/permit for strong parameters
      user_params = params.expect(user: [:name, :email, :bio])

      if user.update(user_params)
        self.errors = {}
      else
        self.errors = user.errors.messages
      end
    end
  end
end
```

You can also use `assign_attributes` if you want to validate before saving:

```ruby
def update_profile(params)
  user_params = params.expect(user: [:name, :email, :bio])

  user.assign_attributes(user_params)

  if user.valid?
    user.save
    self.errors = {}
  else
    self.errors = user.errors.messages
  end
end
```

This works seamlessly with form helpers:

```erb
<form live-form="update_profile">
  <div>
    <label>Name</label>
    <input type="text" name="user[name]" value="<%= user.name %>" />
    <% if errors[:name] %>
      <span class="error"><%= errors[:name].join(", ") %></span>
    <% end %>
  </div>

  <div>
    <label>Email</label>
    <input type="email" name="user[email]" value="<%= user.email %>" />
    <% if errors[:email] %>
      <span class="error"><%= errors[:email].join(", ") %></span>
    <% end %>
  </div>

  <div>
    <label>Bio</label>
    <textarea name="user[bio]"><%= user.bio %></textarea>
  </div>

  <button type="submit">Update Profile</button>
</form>
```

## Custom HTML Attributes

LiveCable provides custom HTML attributes that are automatically transformed into Stimulus attributes. These attributes use a shortened syntax similar to Stimulus but are more concise.

### `live-action`

Triggers a component action when an event occurs.

**Syntax:**
- `live-action="action_name"` - Uses Stimulus default event (click for buttons, submit for forms)
- `live-action="event->action_name"` - Custom event
- `live-action="event1->action1 event2->action2"` - Multiple actions

**Examples:**

```html
<!-- Default event (click) -->
<button live-action="save">Save</button>

<!-- Custom event -->
<button live-action="mouseover->highlight">Hover Me</button>

<!-- Multiple actions -->
<button live-action="click->save focus->track_focus">Save and Track</button>
```

**Transformation:** `live-action="save"` becomes `data-action="live#action_$save"`

### `live-form`

Serializes a form and submits it to a component action.

**Syntax:**
- `live-form="action_name"` - Uses Stimulus default event (submit)
- `live-form="event->action_name"` - Custom event
- `live-form="event1->action1 event2->action2"` - Multiple actions

**Examples:**

```html
<!-- Default event (submit) -->
<form live-form="save">
  <input type="text" name="title" value="<%= title %>">
  <button type="submit">Save</button>
</form>

<!-- On change event -->
<form live-form="change->filter">
  <select name="category">...</select>
</form>

<!-- Multiple actions -->
<form live-form="submit->save change->auto_save">
  <input type="text" name="content" value="<%= content %>">
</form>
```

**Transformation:** `live-form="save"` becomes `data-action="live#form_$save"`

### `live-value-*`

Passes parameters to actions on the same element.

**Syntax:** `live-value-param-name="value"`

**Examples:**

```html
<!-- Single parameter -->
<button live-action="update" live-value-id="123">Update Item</button>

<!-- Multiple parameters -->
<button live-action="create"
        live-value-type="task"
        live-value-priority="high">
  Create Task
</button>
```

**Transformation:** `live-value-id="123"` becomes `data-live-id-param='"123"'`, so the action gets the string `"123"` exactly as written

### `live-reactive`

Updates a reactive variable when an input changes. The corresponding reactive variable must be declared with `writable: true` in the component.

**Syntax:**
- `live-reactive` - Uses Stimulus default event (input for text fields)
- `live-reactive="event"` - Single event
- `live-reactive="event1 event2"` - Multiple events

**Examples:**

```html
<!-- Default event (input) -->
<input type="text" name="username" value="<%= username %>" live-reactive>

<!-- Specific event -->
<input type="text" name="search" live-reactive="keydown">

<!-- Multiple events -->
<input type="text" name="query" live-reactive="keydown keyup">
```

The value sent depends on the input: a checkbox sends `true` or `false` (whether it is checked, regardless of its `value` attribute), a `<select multiple>` sends an Array of the selected option values, and everything else, radio buttons included, sends its `value` as a String.

```html
<input type="checkbox" name="notify" live-reactive <%= 'checked' if notify %>>

<select multiple name="tags" live-reactive="change">
  <% %w[ruby rails].each do |tag| %>
    <option value="<%= tag %>" <%= 'selected' if tags.include?(tag) %>><%= tag %></option>
  <% end %>
</select>
```

**Transformation:** `live-reactive` becomes `data-action="live#reactive"`, and `live-reactive="keydown"` becomes `data-action="keydown->live#reactive"`

### `live-debounce`

Adds debouncing to reactive and form updates to reduce network traffic.

**Syntax:** `live-debounce="milliseconds"`

**Examples:**

```html
<!-- Debounced reactive input (300ms delay) -->
<input type="text" name="search" live-reactive live-debounce="300">

<!-- Debounced form submission (1000ms delay) -->
<form live-form="change->filter" live-debounce="1000">
  <select name="category">...</select>
</form>
```

**Transformation:** `live-debounce="300"` becomes `data-live-debounce-param="300"`

### Complete Example

```html
<div>
  <h2>Search Products</h2>

  <!-- Reactive search with debouncing -->
  <input type="text"
         name="query"
         value="<%= query %>"
         live-reactive
         live-debounce="300">

  <!-- Form with multiple actions and parameters -->
  <form live-form="submit->filter change->auto_filter" live-debounce="500">
    <select name="category">
      <option value="all" <%= 'selected' if category == 'all' %>>All</option>
      <option value="electronics" <%= 'selected' if category == 'electronics' %>>Electronics</option>
    </select>
  </form>

  <!-- Action buttons with parameters -->
  <button live-action="add_to_cart"
          live-value-product-id="<%= product.id %>"
          live-value-quantity="1">
    Add to Cart
  </button>

  <!-- Multiple events -->
  <button live-action="click->save mouseover->preview">
    Save & Preview
  </button>
</div>
```

### Race Condition Handling

When a form action is triggered, the controller manages potential race conditions with pending reactive updates:

1.  **Priority**: Any pending debounced `reactive` message is sent **immediately before** the form action message in the same payload.
2.  **Order**: This guarantees that the server applies the reactive update first, then the form action.
3.  **Debounce Cancellation**: Any pending debounced form or reactive submissions are canceled, ensuring only the latest state is processed.

This mechanism prevents scenarios where a delayed reactive update (e.g., from typing quickly) could arrive after a form
submission and overwrite the changes made by the form action.

## DOM Control Attributes

LiveCable supports special HTML attributes to control how the DOM is updated during morphing.

### `live-ignore`

When `live-ignore` is present on an element, LiveCable (via morphdom) will skip updating that element's children during a re-render.

-   **Usage**: `<div live-ignore>...</div>`
-   **Behavior**: Prevents the element's content from being modified by server updates.

### `live-key`

The `live-key` attribute acts as a hint for the diffing algorithm to identify elements in a list. This allows elements to be reordered rather than destroyed and recreated, preserving their internal state (like input focus or selection).

-   **Usage**: `<div live-key="unique_id">...</div>`
-   **Behavior**: Matches elements across renders to maintain identity.
-   **Notes**:
    -   The key must be unique within the context of the parent element.
    -   `id` attributes are also used as keys if `live-key` is not present, but `live-key` is preferred in loops to avoid ID collisions or valid HTML ID constraints.
    -   Do not use array indices as keys; use a stable identifier from your data (e.g., database ID). If you reorder or add / remove elements from your array the index will no longer match the proper component.
    -   In a `.live.erb` loop, a `live-key` or `id` on the one element the loop body renders also keys its rows, so the server sends only the rows that changed. A loop body that is only a `live(...)` call is keyed by the child's live id. See [Row Keys](https://livecable.io/guide/partial-rendering#row-keys).

**Example:**

```erb
<% todos.each do |todo| %>
  <li live-key="<%= todo.id %>">
    ...
  </li>
<% end %>
```

## Loading States

Every interaction is a round trip to the server. While a message is in flight, LiveCable adds a `live-loading` attribute to the component's root element and to the element that triggered the message, so you can show pending feedback with plain CSS:

```css
button[live-loading] { opacity: 0.5; cursor: wait; }

.spinner { display: none; }
[live-loading] .spinner { display: inline-block; }
```

To prevent double-clicks, mark buttons with `live-disable-with`. The element is disabled while the message is in flight and restored when the server responds. Give the attribute a value to also swap the label:

```erb
<button live-action="checkout" live-disable-with="Processing...">Checkout</button>

<form live-form="save">
  <input type="text" name="title">
  <button type="submit" live-disable-with="Saving...">Save</button>
</form>
```

For forms, put `live-disable-with` on the submit button(s); form values are serialized before anything is disabled. Reactive inputs (`live-reactive`) get the `live-loading` attribute but are never disabled, so typing is not interrupted.

The loading state is cleared when the server answers the message — with the component's own re-render, an error, or a lightweight acknowledgement when no re-render of its own is sent. A render it didn't ask for, such as one pushed by `stream_from`, leaves it on. A message sent while the socket is down is held and sent once it reconnects, and the component's root reads `data-live-status-value="disconnected"` meanwhile. If no reply comes within 30 seconds, the loading state gives up, the status becomes `stalled`, and a `live:stalled` event is dispatched. A component that was refused, by `refuse!` or a `before_connect` that threw `:abort`, reads `refused`, and one whose subscription the server rejected reads `rejected`. See [Loading States](https://livecable.io/guide/loading-states).

## Server Events

Components can trigger DOM events on the client with `dispatch_event` — for scroll-to-bottom, closing modals, toasts, or anything else the client should do after the server finishes:

```ruby
def send_message(params)
  messages << { text: params[:text] }
  dispatch_event('chat:message-sent')
end
```

Events fire as bubbling `CustomEvent`s from the component's root element **after the DOM has been morphed**, so handlers see the updated markup. Plain Stimulus `data-action` syntax handles them — no LiveCable-specific JavaScript:

```erb
<div data-controller="chat" data-action="chat:message-sent->chat#scrollToBottom">
  ...
</div>
```

Pass a payload (`dispatch_event('toast:show', message: 'Saved')`, available as `event.detail`) or target global listeners with `dispatch_event('analytics:tracked', window: true)`. Events work from actions, lifecycle callbacks, and `stream_from` callbacks, and are delivered exactly once, in order, whether or not the action re-rendered.

## Compound Components

By default, components render the partial at `app/views/live/component_name.html.live.erb`. You can organize your templates differently by marking a component as `compound`.

```ruby
module Live
  class Checkout < LiveCable::Component
    compound
    # Component will look for templates in app/views/live/checkout/
  end
end
```

When `compound` is used, the component will look for its template in a directory named after the component. By default, it renders `app/views/live/component_name/component.html.live.erb`.

### Dynamic Templates with `variant`

Override the `variant` method to dynamically switch between different templates:

```ruby
module Live
  class Wizard < LiveCable::Component
    compound
    reactive :current_step, -> { "account" }
    reactive :form_data, -> { {} }

    actions :next_step, :previous_step

    def variant
      current_step  # Renders app/views/live/wizard/account.html.live.erb, etc.
    end

    def next_step(params)
      form_data.merge!(params.permit(:email, :name, :card_number).to_h)
      self.current_step = case current_step
        when "account" then "billing"
        when "billing" then "confirmation"
        else "complete"
      end
    end

    def previous_step
      self.current_step = case current_step
        when "billing" then "account"
        when "confirmation" then "billing"
        else current_step
      end
    end
  end
end
```

This creates a multi-step wizard with templates in:
- `app/views/live/wizard/account.html.live.erb`
- `app/views/live/wizard/billing.html.live.erb`
- `app/views/live/wizard/confirmation.html.live.erb`
- `app/views/live/wizard/complete.html.live.erb`

## Using Component Methods for Memory Efficiency

You can call component methods instead of storing large datasets in reactive variables.

**Why this matters:** Reactive variables are stored in memory in the server-side container. For large datasets (like paginated results), this can add up quickly and consume unnecessary memory.

**Best practice:** Use reactive variables for state (like page numbers, filters), but call methods to fetch data on-demand during rendering:

```ruby
module Live
  class ProductList < LiveCable::Component
    reactive :page, -> { 0 }
    reactive :category, -> { "all" }

    actions :next_page, :prev_page, :change_category

    def products
      # Fetched fresh on each render, not stored in memory
      Product.where(category_filter)
             .offset(page * 20)
             .limit(20)
    end

    def next_page
      self.page += 1
    end

    def prev_page
      self.page = [page - 1, 0].max
    end

    def change_category(params)
      self.category = params[:category]
      self.page = 0
    end

    private

    def category_filter
      category == "all" ? {} : { category: category }
    end
  end
end
```

### In `.live.erb` Templates

`.live.erb` templates automatically forward method calls to your component through `method_missing`, so you can call component methods and reactive variables directly:

```erb
<%# app/views/live/product_list.html.live.erb %>
<div>
  <div class="products">
    <% products.each do |product| %>
      <div class="product">
        <h3><%= product.name %></h3>
        <p><%= product.price %></p>
      </div>
    <% end %>
  </div>

  <div class="pagination">
    <button live-action="prev_page">Previous</button>
    <span>Page <%= page + 1 %></span>
    <button live-action="next_page">Next</button>
  </div>
</div>
```

### In Regular `.erb` or Other Templating Languages

If you're using regular `.erb` files or other templating languages, you must use the `component` local to call component methods. Reactive variables are locals in every template and hold the plain value, while `component.items` returns the change-tracking wrapper:

```erb
<%# app/views/live/product_list.html.erb %>
<div>
  <div class="products">
    <% component.products.each do |product| %>
      <div class="product">
        <h3><%= product.name %></h3>
        <p><%= product.price %></p>
      </div>
    <% end %>
  </div>

  <div class="pagination">
    <button live-action="prev_page">Previous</button>
    <span>Page <%= page + 1 %></span>
    <button live-action="next_page">Next</button>
  </div>
</div>
```

This approach:
- Keeps only `page` and `category` in memory (lightweight)
- Fetches the 20 products fresh on each render
- Prevents memory bloat when dealing with large datasets
- Still provides reactive updates when `page` or `category` changes

## Streaming from ActionCable Channels

LiveCable components can subscribe to ActionCable channels using the `stream_from` method. This allows components to react to real-time broadcasts from anywhere in your application, making it easy to build collaborative features like chat rooms, live notifications, or shared dashboards.

### Basic Usage

Call `stream_from` in the `after_connect` lifecycle callback to subscribe to a channel. This chat inserts each message it is sent into a [collection stream](#collection-streams), so the page gets only the new message:

```ruby
module Live
  module Chat
    class ChatRoom < LiveCable::Component
      stream :messages, dom_id: ->(message) { "message-#{message['id']}" }

      after_connect :subscribe_to_chat

      private

      def subscribe_to_chat
        stream_from("chat_messages", coder: ActiveSupport::JSON) do |data|
          stream_insert :messages, data
        end
      end
    end
  end
end
```

```erb
<div>
  <ul live-stream="messages">
    <%= live_stream_for :messages do |message| %>
      <li><%= message['text'] %></li>
    <% end %>
  </ul>
</div>
```

A callback can also set reactive variables, as an action does. Streams stop when the component disconnects. To stop one sooner, as when a chat switches rooms, call `stop_stream_from` with its name, or `stop_stream` to stop them all.

### Broadcasting to Streams

Any part of your application can broadcast to the stream using ActionCable's broadcast API:

```ruby
module Live
  module Chat
    class ChatInput < LiveCable::Component
      reactive :message
      actions :send_message

      def send_message(params)
        return if params[:message].blank?

        message_data = {
          id: SecureRandom.uuid,
          text: params[:message],
          timestamp: Time.now.to_i,
          user: current_user.as_json(only: [:id, :first_name, :last_name])
        }

        # Broadcast to the chat stream
        ActionCable.server.broadcast("chat_messages", message_data)

        # Clear the input
        self.message = ""
      end
    end
  end
end
```

### How It Works

When a broadcast is received:

1. The stream callback is executed with the broadcast payload
2. You can update reactive variables, or insert, update and delete a collection stream's rows, inside the callback
3. LiveCable automatically detects the changes and broadcasts updates to all affected components
4. All components sharing the same reactive variables are re-rendered

### Key Features

- **Automatic re-rendering**: Changes to reactive variables inside stream callbacks trigger re-renders
- **Shared state**: Combine with `shared: true` reactive variables to sync state across multiple component instances
- **Connection-scoped**: Each user's component instances receive broadcasts independently
- **Coder support**: Use `coder: ActiveSupport::JSON` to automatically decode JSON payloads

### Use Cases

- **Chat applications**: Real-time message updates across all participants
- **Live notifications**: Push notifications to specific users or groups
- **Collaborative editing**: Sync changes across multiple users viewing the same document
- **Live dashboards**: Update metrics and charts in real-time
- **Presence tracking**: Show who's currently online or viewing a resource

## Collection Streams

A collection stream is a list whose rows the server doesn't keep: chat messages, notifications, log lines. Declare it with its initial rows, render it inside an element named by `live-stream`, and change it a row at a time. Each change sends the page that one row, and the page patches it into the list without rebuilding the component.

```ruby
class Live::Chat < LiveCable::Component
  reactive :room_id
  stream :messages, ->(chat) { Message.where(room_id: chat.room_id).order(:id).last(50) }

  after_connect do
    stream_from("chat_room_#{room_id}", coder: ActiveSupport::JSON) do |payload|
      message = Message.find_by(id: payload['id'])
      stream_insert(:messages, message) if message
    end
  end
end
```

```erb
<div class="chat">
  <ul class="messages" live-stream="messages">
    <%= live_stream_for :messages do |message| %>
      <li><%= message.body %></li>
    <% end %>
  </ul>
</div>
```

`stream_insert` (at the end, or the start with `at: :start`), `stream_update`, `stream_delete` and `stream_reset` work from actions, `stream_from` callbacks and `after_connect`; `limit:` caps the rows the page keeps. Upgrade the gem and the npm package together. See [Collection Streams](https://livecable.io/guide/collection-streams).

## Testing Components

LiveCable includes a test harness for fast, browser-free component tests. Actions go through the real message pipeline (whitelisting, parameter parsing, change tracking, re-rendering), so tests exercise what production runs:

```ruby
RSpec.describe Live::Counter do
  include LiveCable::Testing

  it 'increments by the step size' do
    counter = live_mount('counter', step: 2)

    counter.perform(:increment)

    expect(counter.count).to eq(2)
    expect(counter.rendered).to have_css('[data-testid="counter-value"]', text: '2')
  end
end
```

The harness supports client reactive updates (`set_reactive`), broadcast assertions (`broadcasts(:_refresh)`), simulated stream broadcasts (`receive_stream`), shared state across components mounted on the same connection, connection identifiers like `current_user`, and lifecycle testing via `unmount`. See the [testing guide](https://livecable.io/guide/testing) for the full API.

## Error Handling

When an unhandled exception is raised by a component action, a `live-reactive` write, a `before_dispatch` or `stream_from` callback, or while the component subscribes or renders, LiveCable replaces the component in the DOM with an error message and cleans up the server-side component. An error while a parent renders a child, including one from the child's initial values or render callbacks, replaces the parent.

### Handling Errors with `rescue_from`

Components include `ActiveSupport::Rescuable`, so they can handle an error themselves. The message is still answered, and anything the handler changes is re-rendered:

```ruby
rescue_from ActiveRecord::RecordNotFound do
  self.notice = 'That record is gone.'
end
```

See [Error Handling](https://livecable.io/guide/error-handling).

To stop a component the person may no longer use, call `refuse!(reason)`: the
component is kept on the page, marked refused, and `live:refused` fires from
it. See [Refusing a Component](https://livecable.io/guide/error-handling#refusing-a-component).

### Default Behaviour

In development and test environments (`verbose_errors` is `true` by default), the error message shows the component class name, the exception class and message, and a full backtrace:

```
MyComponent - RuntimeError: something went wrong
  app/live/my_component.rb:12:in 'do_something'
  ...
```

In production (`verbose_errors` defaults to `false`), a generic message is shown with no internal details:

```
An error occurred
```

### Configuration

Override the default in an initializer:

```ruby
# config/initializers/live_cable.rb
LiveCable.configure do |config|
  config.verbose_errors = false  # never show details
  # or
  config.verbose_errors = true   # always show details (not recommended in production)
end
```

## License

This project is available as open source under the terms of the MIT License.
