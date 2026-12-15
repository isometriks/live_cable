# Configuration

Set options in an initializer:

```ruby
# config/initializers/live_cable.rb
LiveCable.configure do |config|
  config.verbose_errors = false
end
```

## `verbose_errors`

Whether the error a component is replaced with shows the exception's class,
message and backtrace, or only "An error occurred". Errors are reported with
`Rails.error.report` either way.

**Default:** `true` outside production, `false` in production.

See [Error Handling](/guide/error-handling#default-behaviour).

## `verify_stream_items`

Whether [collection streams](/guide/collection-streams) check what the compiler
can't see. With it on, rendering raises `LiveCable::Error`:

- when a row element that sets its own `id` renders something other than the
  row's key there, naming the `dom_id:` that would match it;
- when a component's template doesn't render a stream the component declares.
  Compound components aren't checked, since a variant may leave a stream out.

The checks run every row's `id` code once more, so leave them off in
production.

**Default:** `true` outside production, `false` in production. It is on in the
test environment, so `LiveCable::Testing` specs run the checks.

## `warn_unkeyed_loops`

Whether a `.live.erb` loop without [row keys](/guide/partial-rendering#row-keys)
logs a warning, once per loop, naming its file and line and how to key it:

- when its rows render form fields: `<input>` (other than hidden and button
  types), `<select>`, `<textarea>`, or a form helper such as `f.text_field`
  or `check_box_tag`, in the row or a live partial it renders;
- when one render gives it more than 50 rows.

A loop over a literal or a constant, a loop whose rows are only `live(...)` calls, and
collection streams never warn.

The option is read when a template compiles. With it off, the compiled
template has no checks, so it costs nothing per render; turning it on or off
takes effect for templates compiled afterwards.

**Default:** `true` in development, `false` elsewhere, test included.

## Next Steps

- [Component API](/api/component)
- [View Helpers](/api/helpers)
