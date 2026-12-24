# Actions & Events

Actions allow you to call server-side methods from the frontend. LiveCable provides a secure, declarative API for handling user interactions.

## Defining Actions

Use the `actions` class method to whitelist which methods can be called from the frontend:

```ruby
module Live
  class TodoList < LiveCable::Component
    reactive :todos, -> { [] }
    reactive :filter, -> { "all" }
    
    actions :add_todo, :remove_todo, :toggle_todo, :change_filter
    
    def add_todo(params)
      todos << {
        id: SecureRandom.uuid,
        text: params[:text],
        completed: false
      }
    end
    
    def remove_todo(params)
      todos.reject! { |todo| todo[:id] == params[:id] }
    end
    
    def toggle_todo(params)
      todo = todos.find { |t| t[:id] == params[:id] }
      todo[:completed] = !todo[:completed] if todo
    end
    
    def change_filter(params)
      self.filter = params[:filter]
    end
  end
end
```

::: warning Security
Only methods explicitly listed in `actions` can be called from the frontend. This prevents unauthorized access to internal component methods.
:::

A subclass inherits its parent's `actions`, except any it makes private. One that lists its own allows only those, so repeat the parent's to add to them:

```ruby
module Live
  class AdminTodoList < TodoList
    actions(*superclass.allowed_actions, :purge)
  end
end
```

## Action Parameters

Action methods can optionally accept a `params` argument:

```ruby
# No parameters needed
def increment
  self.count += 1
end

# With parameters
def add_item(params)
  items << params[:item]
end

# Optional, so Ruby code can call search without any
def search(params = {})
  self.query = params[:q].to_s
end
```

An action whose first positional argument is required, optional (`params = {}`) or a splat (`*args`) is called with the params, even when the client sent none, so an optional argument's default applies only to calls from your own code. An action with no positional arguments, or only keyword arguments, is called with none.

A forwarder takes whatever the method it forwards to takes. A splat over another method, such as a `(*)`, `(...)` or `(*args)` wrapper prepended over an action, or an RSpec stub of it, is called with the params only if the method it wraps takes them. An action defined with `delegate`, or served by `method_missing`, is called with none, so its target should take no arguments.

### Working with ActionController::Parameters

The `params` argument is an `ActionController::Parameters` instance, which means you can use strong parameters and all standard Rails parameter handling methods:

```ruby
module Live
  class UserProfile < LiveCable::Component
    reactive :user, ->(c) { User.find(c.defaults[:user_id]) }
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

Rendered with the user ID as a default, which the `user` lambda loads:

```erb
<%= live('user_profile', id: "profile-#{@user.id}", user_id: @user.id) %>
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
    <span class="error <%= 'hidden' unless errors[:name] %>">
      <%= errors[:name]&.join(", ") %>
    </span>
  </div>

  <div>
    <label>Email</label>
    <input type="email" name="user[email]" value="<%= user.email %>" />
    <span class="error <%= 'hidden' unless errors[:email] %>">
      <%= errors[:email]&.join(", ") %>
    </span>
  </div>

  <div>
    <label>Bio</label>
    <textarea name="user[bio]"><%= user.bio %></textarea>
  </div>

  <button type="submit">Update Profile</button>
</form>
```

## Calling Actions from Views

LiveCable provides custom HTML attributes that are automatically transformed into Stimulus attributes by the DOM observer.

### The `live-action` Attribute

Use `live-action` to trigger component actions when an event occurs.

**Syntax:**
- `live-action="action_name"` - Uses Stimulus default event (click for buttons, submit for forms)
- `live-action="event->action_name"` - Custom event
- `live-action="event1->action1 event2->action2"` - Multiple actions

**Examples:**

```erb
<!-- Default event (click for buttons) -->
<button live-action="increment">Increment</button>

<!-- Custom event -->
<button live-action="mouseover->highlight">Hover Me</button>

<!-- Multiple actions -->
<button live-action="click->save focus->track_focus">Save and Track</button>
```

### Passing Parameters with `live-value-*`

Use `live-value-*` attributes to pass parameters to actions:

**Syntax:** `live-value-param-name="value"`

```erb
<!-- Single parameter -->
<button live-action="remove_todo" live-value-id="<%= todo[:id] %>">
  Delete
</button>

<!-- Multiple parameters -->
<button live-action="add_item"
        live-value-name="<%= product.name %>"
        live-value-price="<%= product.price %>">
  Add to Cart
</button>
```

The action gets each value as the string written in the attribute: `live-value-price="1.50"` arrives as `params[:price] == "1.50"`, and a 20-digit id keeps every digit. Convert it in the action, as in `params[:id].to_i` or `BigDecimal(params[:price])`. A `data-live-*-param` attribute you write yourself is a plain Stimulus param, which Stimulus parses as JSON, so `"1.50"` there arrives as `"1.5"`.

### The `live-form` Attribute

Use `live-form` to serialize and submit entire forms.

**Syntax:**
- `live-form="action_name"` - Uses Stimulus default event (submit)
- `live-form="event->action_name"` - Custom event
- `live-form="event1->action1 event2->action2"` - Multiple actions

**Examples:**

```erb
<!-- Default event (submit) -->
<form live-form="save">
  <input type="text" name="title" value="<%= title %>">
  <input type="text" name="description" value="<%= description %>">
  <button type="submit">Save</button>
</form>

<!-- On change event -->
<form live-form="change->filter">
  <select name="category">
    <option value="all" <%= 'selected' if category == 'all' %>>All</option>
    <option value="electronics" <%= 'selected' if category == 'electronics' %>>Electronics</option>
  </select>
</form>

<!-- Multiple actions -->
<form live-form="submit->save change->auto_save">
  <input type="text" name="content" value="<%= content %>">
</form>
```

The reply to a `live-form` submission gives that form's fields, hidden ones included, and fields tied to it with `form=`, the values the server rendered. Any other render, including the reply to a button or another field in the same form, leaves a field the user typed into (any `<input>` other than a checkbox, radio, file, hidden or button, and a `<textarea>`) as typed unless the server's value for it changed. A checkbox, radio or select takes the server's value, except in a render that only [patched rows in place](/guide/partial-rendering#patching-rows-in-place) and doesn't answer the component's own message, which leaves the fields outside those rows as the user set them. Render each field's current value, as the fields above do: otherwise the select goes back to its first option and the input to blank, while the page shows the new value elsewhere.

The button that submitted the form is sent with its fields when it has a `name`, as in an ordinary form, so one action can serve two buttons:

```erb
<form live-form="save">
  <input type="text" name="title">
  <button name="then" value="close">Save</button>
  <button name="then" value="another">Save and add another</button>
</form>
```

```ruby
def save(params)
  todos << params[:title]
  self.open = params[:then] == 'another'
end
```

Pressing Enter in a field submits with the form's first submit button, so put the usual one first. `f.submit` names its button `commit`, so its label arrives as `params[:commit]`.

A `live-form` can't upload files. A file field is left out of what it sends, and the browser console says so when one was chosen. Put the file in an ordinary form that posts to a controller, or upload it first, for example with Active Storage's `DirectUpload`, and send the signed id it returns in a hidden field.

A form with a row per record, such as one built by `fields_for` or nested attributes, needs a key on each row's element, or rows are matched by position and what the user typed can move to another row when one is removed. See [Rows That `fields_for` Builds](/guide/partial-rendering#rows-that-fields-for-builds).

The action method receives all form fields as parameters:

```ruby
def save(params)
  self.title = params[:title]
  self.description = params[:description]
  # ... save logic
end

def filter(params)
  self.category = params[:category]
end
```

`live-value-*` attributes on the form element are sent along with its fields, so an action can tell which record a form is for:

```erb
<form live-form="rename" live-value-todo-id="<%= todo.id %>">
  <input type="text" name="title" value="<%= todo.title %>">
</form>
```

```ruby
def rename(params)
  Todo.find(params[:todo_id]).update!(title: params[:title])
end
```

#### Validating a Form

`live-form` sends on the form's `submit` event, which the browser fires only once the form passes its own validation. A field with `required`, `minlength`, `pattern` or a message set with `setCustomValidity` stops the submit before anything is sent, and the browser shows its message; what was typed stays. A script that only calls `event.preventDefault()` on `submit` doesn't stop LiveCable's own listener, so mark the field invalid instead.

Validation on the server re-renders the component to show its error, and that render is the reply to the form, so the form's fields take the values the server rendered: a field the template renders empty comes back empty. Render what was submitted back into the field, as a Rails form does when it re-renders with errors:

```ruby
reactive :draft, -> { '' }
reactive :error

def add(params)
  title = params[:title].to_s.strip

  if title.length < 10
    self.draft = title
    self.error = 'Use at least 10 characters'
    return
  end

  todos << { title: }
  self.draft = ''
  self.error = nil
end
```

```erb
<form live-form="add">
  <input name="title" value="<%= draft %>" minlength="10" required>
  <p><%= error %></p>
</form>
```

With `form_with model:`, the fields render the model's values, which still hold what was submitted, along with its errors.

### Asking First with `live-confirm`

Add `live-confirm` with a question to have the user agree before anything is sent:

```erb
<button live-action="delete" live-value-id="<%= todo.id %>" live-confirm="Delete this todo?">Delete</button>
```

On a `live-form` it asks at each event that would send the form, before any `live-debounce`. On a submit button inside the form it asks only for that button, in place of the form's own question. A blank value asks nothing, on a button even when its form has a question, so the question can be conditional: `live-confirm="<%= 'Discard changes?' if dirty %>"`. `live-reactive` fields don't ask.

Put it on buttons and forms. A checkbox or select has already changed by the time it asks, and stays changed if the answer is no.

It uses the browser's `confirm` box. To use a dialog of your own, replace `LiveController.confirm` where you register the controller. It gets the question and the element, and returns `true` or `false`, or a promise of one:

```javascript
LiveController.confirm = (message, element) => myDialog.ask(message)
```

What is sent is what the page held when the question was asked. Until the promise settles, the same element doesn't ask again, so settle it however the dialog closes.

### Moving Focus with `live-focus`

When an action replaces the button that was clicked, the browser drops focus to the top of the page, and someone on a keyboard loses their place. Mark where it should go with `live-focus`:

```erb
<% if editing %>
  <form live-form="save">
    <input name="title" value="<%= title %>" live-focus>
    <button>Save</button>
  </form>
<% else %>
  <h2><%= title %></h2>
  <button live-action="edit" live-focus>Edit</button>
<% end %>
```

Clicking Edit puts the cursor in the field, and saving puts focus back on Edit.

An element takes focus when it arrives, or gains the attribute, in the reply to an action this component called. One that was already there doesn't take it again. The reply to a `live-reactive` field or to `live-visible` doesn't move focus, so typing and scrolling aren't interrupted. A render someone else caused, such as a broadcast, never moves focus, and neither does the page load; use `autofocus` for that. If a reply brings several, the first gets it.

### Loading More on Scroll with `live-visible`

`live-visible` calls an action when its element scrolls into view. Put it on an element after a list, and render that element only while there is more to load:

```erb
<ul>
  <% posts.each do |post| %>
    <li id="<%= dom_id(post) %>"><%= post.title %></li>
  <% end %>
</ul>

<% if more? %>
  <p live-visible="load_more">Loading more…</p>
<% end %>
```

```ruby
reactive :limit, -> { 20 }

actions :load_more

def posts = Post.order(id: :desc).limit(limit)

def more? = limit < Post.count

def load_more
  self.limit += 20
end
```

It takes `live-value-*` params, as `live-action` does, and sends one message at a time. If the element is still in view after the reply, because the rows didn't fill the screen, the action runs again, but only if the number of elements in the component changed. An action that finds nothing more to show runs once, not in a loop.

While the element stays in view, a broadcast that adds or removes elements makes the action run again too. Use it to load more, not for something that should happen once, such as marking a chat read.

The page load counts as soon as it connects. A list that JavaScript scrolls to its end, such as a chat, is at its top until then, so the element at its top would load a page straight away. Leave the attribute off until the component has connected:

```ruby
reactive :ready, -> { false }

after_connect { self.ready = true }
```

```erb
<% if more? %>
  <p <% if ready %>live-visible="load_older"<% end %>>Loading older messages…</p>
<% end %>
```

For a list long enough to page through, a [collection stream](/guide/collection-streams#loading-older-messages) sends only the new rows. The same attribute works there, at the top of a chat for older messages too.

### The `live-reactive` Attribute

Use `live-reactive` to sync input values with reactive variables. The corresponding reactive variable must be declared with `writable: true` in the component — see [Writable Reactive Variables](/guide/reactive-variables#writable-reactive-variables).

**Syntax:**
- `live-reactive` - Uses Stimulus default event (input for text fields)
- `live-reactive="event"` - Single event
- `live-reactive="event1 event2"` - Multiple events

**Examples:**

```erb
<!-- Default event (input) -->
<input type="text" name="username" value="<%= username %>" live-reactive>

<!-- Specific event -->
<input type="text" name="search" live-reactive="keydown">

<!-- Multiple events -->
<input type="text" name="query" live-reactive="keydown keyup">
```

The value sent depends on the input: a checkbox sends `true` or `false` (whether it is checked, regardless of its `value` attribute), a `<select multiple>` sends an Array of the selected option values, and everything else, radio buttons included, sends its `value` as a String.

```erb
<input type="checkbox" name="notify" live-reactive <%= 'checked' if notify %>>

<select multiple name="tags" live-reactive="change">
  <% %w[ruby rails].each do |tag| %>
    <option value="<%= tag %>" <%= 'selected' if tags.include?(tag) %>><%= tag %></option>
  <% end %>
</select>
```

::: warning
The `name` attribute must match a reactive variable declared with `writable: true`. Without it, the server will reject the update. This prevents DOM manipulation attacks where a user changes an input's `name` to target a variable that was never meant to be client-settable.
:::

### The `live-debounce` Attribute

Add debouncing to reactive and form updates to reduce network traffic.

**Syntax:** `live-debounce="milliseconds"`

**Examples:**

```erb
<!-- Debounced reactive input (300ms delay) -->
<input type="text" name="search" live-reactive live-debounce="300">

<!-- Debounced form submission (1000ms delay) -->
<form live-form="change->filter" live-debounce="1000">
  <select name="category">...</select>
</form>
```

::: tip Typing during a re-render
While a field has focus, a re-render keeps what has been entered into it unless the server changed the field's value, so text typed since the last debounced update survives a render pushed by `stream_from` or by another component. So does a field the user typed into and then left (text, number, date and the like, or a textarea), such as a description filled in before moving on to its price. A checkbox, radio or select still takes the server's value. A re-render that answers the form the field was submitted from, a field tied to it with `form=` included, still applies the server's value, so a form whose action re-renders the component still clears its input after a submit. So does the reply to a click that sent a debounced field's pending update with it, so an action that resets the field's variable clears it. The reply to a button or another field in the same form answers only that trigger and leaves the rest of the form as typed. A reply to a field's own `live-reactive` update applies the server's value too, unless it only echoes the value the field sent or renders no value for it, like an unbound `<input name="search" live-reactive>`: then what has been typed since is kept, focused or not, and the next update sends it. Every other render leaves a field the server doesn't track as typed, and the reply to its own form clears it only if that reply re-renders the component. An action that changes nothing the template reads doesn't re-render the component, so its form keeps what was typed; to clear it then, bind the field to a reactive variable and reset that in the action, as the `ChatInput` in [Broadcasts (stream_from)](/guide/streaming) does. If it writes a reactive variable the template doesn't show, though, a part that reads a non-reactive `shared` variable or a local an earlier tag assigns still re-renders, and that reply resets the form. A form that sends on `change` or `input` is answered after every change, and each reply that re-renders the component resets the fields the template doesn't bind, so bind them to reactive variables.
:::

## Complete Example

Here's a comprehensive example showing all the custom attributes:

```erb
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
  <% products.each do |product| %>
    <div>
      <h3><%= product.name %></h3>
      <button live-action="add_to_cart"
              live-value-product-id="<%= product.id %>"
              live-value-quantity="1">
        Add to Cart
      </button>
    </div>
  <% end %>

  <!-- Multiple events -->
  <button live-action="click->save mouseover->preview">
    Save & Preview
  </button>
</div>
```

## Race Condition Handling

When a form action is triggered, LiveCable manages potential race conditions with pending reactive updates:

1. **Priority**: Any pending debounced message, `live-reactive` update or debounced form, is sent **ahead of** the action in the same payload, and its timer is cleared
2. **Order**: Pending messages go in the order they were triggered, and the server applies a payload in order, so the reactive update lands first, then the form action
3. **Debounce Firing**: When one debounce fires while others are pending, they all go together, still in the order they were triggered, so a slider and a number field bound to one variable end on whichever was changed last

This prevents scenarios where a delayed reactive update (e.g., from typing quickly) could arrive after a form submission and overwrite the changes made by the form action.

## Calling Actions from Custom Stimulus Controllers

Use the LiveCable blessing to call actions from your own controllers:

```javascript
// Enable the blessing
import { Controller } from "@hotwired/stimulus"
import LiveCableBlessing from "@isometriks/live_cable/blessing"

Controller.blessings = [
  ...Controller.blessings,
  LiveCableBlessing
]
```

Then use `liveCableAction` in your controllers:

```javascript
export default class extends Controller {
  submit() {
    this.liveCableAction('save', {
      title: this.titleTarget.value,
      priority: 'high'
    })
  }
  
  cancel() {
    this.liveCableAction('reset')
  }
}
```

The action will be dispatched as a DOM event that bubbles up to the nearest LiveCable component.

## Error Handling

If an action raises an unhandled error, LiveCable replaces the component in the DOM with an error message and cleans up the server-side component. See [Error Handling](/guide/error-handling) for the full details, including how to configure verbosity.

## Best Practices

### Do

✅ Always whitelist actions using the `actions` class method  
✅ Use descriptive action names that indicate what they do  
✅ Validate parameters inside action methods  
✅ Keep action methods focused on a single task  
✅ Use debouncing for search inputs and auto-save features

### Don't

❌ Don't call private methods from the frontend (they won't work)  
❌ Don't perform long-running operations in action methods  
❌ Don't trust client input - always validate and sanitize  
❌ Don't forget to handle edge cases and errors

## Next Steps

- [Create compound components](/guide/compound-components)
- [Stream from ActionCable channels](/guide/streaming)
- [Error handling](/guide/error-handling)
- [Understand the architecture](/guide/architecture)
