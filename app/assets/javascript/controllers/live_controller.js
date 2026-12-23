import { Controller } from "@hotwired/stimulus"
import SubscriptionManager from "@isometriks/live_cable/subscriptions"
import LoadingState from "@isometriks/live_cable/loading"

export default class extends Controller {
  /**
   * Asks the question in a live-confirm attribute. Replace it to use a dialog
   * of your own; it may return a promise.
   * @type {(message: string, element: Element) => boolean|Promise<boolean>}
   */
  static confirm = (message) => window.confirm(message)

  static values = {
    // Opaque signed blob produced by the server; forwarded verbatim to the
    // channel on subscribe, where it is verified and decoded.
    defaults: String,
    status: String,
    component: String,
    actions: Array,
    id: String,
  }

  #subscription
  #debounces = new Map()
  #loading
  #wasLoading = false
  #moved = false

  #callActionCallback = (event) => {
    event.stopPropagation()

    const { action, params } = event.detail

    this.sendCall(action, params, event.target)
  }

  connect() {
    const moved = this.#moved
    this.#moved = false

    if (!moved) {
      this.#loading = new LoadingState(this.element, { onStalled: () => this.#stalled() })
    }
    this.element.addEventListener("call", this.#callActionCallback)

    this.#subscription = SubscriptionManager.subscribe(
      this.idValue,
      this.componentValue,
      this.defaultsValue,
      this
    )

    // The subscription outlives a controller, so messages held from before a
    // disconnect need this controller's watchdog
    for (let i = moved ? 0 : this.#subscription.pendingCount; i > 0; i--) {
      this.#loading.start()
    }

    // Reconnected after a morph moved the element: the reset in disconnect
    // left its pending elements without the renders they skipped
    if (this.#wasLoading) {
      this.#wasLoading = false
      this.#subscription.catchUp()
    }
  }

  actionsValueChanged() {
    this.actionsValue.forEach((action) => {
      this[`action_$${action}`] = ({ params, currentTarget }) => {
        this.#confirmed([currentTarget], () => {
          this.sendCall(action, this.#convertKeysToSnakeCase(params), currentTarget)
        })
      }

      this[`form_$${action}`] = ({ params, currentTarget, submitter }) => {
        this.#confirmed([submitter, currentTarget], () => {
          this.#form(action, currentTarget, params, submitter)
        })
      }
    })
  }

  // The first element with a question asks it; without one, proceed runs at once
  #confirmed(elements, proceed) {
    const element = elements.find((candidate) => candidate?.getAttribute('live-confirm'))

    if (!element) {
      proceed()
      return
    }

    const answer = this.constructor.confirm(element.getAttribute('live-confirm'), element)

    if (typeof answer?.then === 'function') {
      answer.then((confirmed) => confirmed && this.element.isConnected && proceed())
    } else if (answer) {
      proceed()
    }
  }

  disconnect() {
    this.element.removeEventListener("call", this.#callActionCallback)

    // Moved, not removed: Stimulus connects it again at once, and the
    // messages in flight still answer to this element
    if (this.element.isConnected && this.#loading?.active) {
      this.#moved = true
      return
    }

    // A new controller brings its own loading state; don't leave this one's
    // watchdog to fire on an element that has gone
    this.#wasLoading = this.#loading?.active ?? false
    this.#loading?.reset()
  }

  sendCall(action, params = {}, trigger = null) {
    this.#loading.start(trigger)
    this.#subscription.send(
      this.#flushDebounced(this.#callMessage(params, action))
    )
  }

  // Called by the subscription when the server answers a message (its
  // reply, an ack, or an error). Restores any live-loading / live-disable-with
  // state once all in-flight messages have been answered, and returns true
  // when it did.
  finishLoading() {
    return this.#loading?.finish() ?? false
  }

  // Whether any message is still awaiting a server response
  get isLoading() {
    return this.#loading?.active ?? false
  }

  // How many messages are still awaiting a server response
  get inFlight() {
    return this.#loading?.inFlight ?? 0
  }

  // Called by the subscription when the component is being torn down.
  resetLoading() {
    this.#loading?.reset()
  }

  // The loading state gave up waiting for a reply. Anything still held for a
  // reconnect is dropped with it, so a message the page has said didn't go
  // through can't go through later - the user would click again, and it
  // would run twice. A message already sent can't be recalled; the event
  // says how many were dropped so the page can word its message.
  #stalled() {
    const discarded = this.#subscription?.discardPending() ?? 0

    this.#subscription?.catchUp()
    this.statusValue = 'stalled'
    this.element.dispatchEvent(new CustomEvent('live:stalled', {
      bubbles: true,
      detail: { discarded },
    }))
  }

  #callMessage(params, action) {
    return {
      _action: action,
      params: new URLSearchParams(params).toString(),
    }
  }

  #convertKeysToSnakeCase(params) {
    return Object.fromEntries(
      Object.entries(params).map(([key, value]) => [
        key.replace(/([A-Z])/g, '_$1').toLowerCase(),
        value
      ])
    )
  }

  reactive({ target, params }) {
    const debounce = params?.debounce

    if (debounce) {
      this.#setDebounce(target, debounce, () => {
        this.#sendReactive(target)
      }, this.#reactiveMessage(target))
    } else {
      this.sendReactive(target)
    }
  }

  sendReactive(target) {
    this.#clearDebounce(target)
    this.#sendReactive(target)
  }

  #sendReactive(target) {
    // Never disable reactive inputs while in flight - it would drop focus
    this.#loading.start(target, { disable: false })
    this.#subscription.send(
      this.#flushDebounced(this.#reactiveMessage(target), target)
    )
  }

  #reactiveMessage(target) {
    return {
      _action: '_reactive',
      name: target.name,
      value: this.#reactiveValue(target),
    }
  }

  #reactiveValue(target) {
    if (target.type === 'checkbox') {
      return target.checked
    }

    if (target.type === 'select-multiple') {
      return Array.from(target.selectedOptions, (option) => option.value)
    }

    return target.value
  }

  #form(action, currentTarget, params, submitter) {
    const { debounce, ...values } = params

    if (debounce) {
      this.#setDebounce(currentTarget, debounce, () => {
        this.#sendForm(action, currentTarget, values, submitter)
      }, this.#callMessage(this.#formParams(currentTarget, values, submitter), action))
    } else {
      this.sendForm(action, currentTarget, values, submitter)
    }
  }

  sendForm(action, formEl, values = {}, submitter = null) {
    this.#clearDebounce(formEl)
    this.#sendForm(action, formEl, values, submitter)
  }

  #sendForm(action, formEl, values, submitter) {
    // Serialize before starting the loading state - disabled controls
    // (live-disable-with) are excluded from FormData
    const params = this.#formParams(formEl, values, submitter)

    this.#loading.start(formEl)

    this.#subscription.send(
      this.#flushDebounced(this.#callMessage(params, action), formEl)
    )
  }

  #formParams(formEl, values, submitter) {
    const params = new URLSearchParams()
    // A debounced send may find the button gone from the form, which FormData refuses
    const button = submitter?.form === formEl ? submitter : null

    for (const [name, value] of new FormData(formEl, button)) {
      if (!(value instanceof File)) {
        params.append(name, value)
      } else if (value.name !== '') {
        console.error(
          `[LiveCable] The file in "${name}" wasn't sent: a live-form can't upload files. ` +
          'Send it with an ordinary form, or upload it first and send its signed id.'
        )
      }
    }

    Object.entries(this.#convertKeysToSnakeCase(values)).forEach(([key, value]) => params.append(key, value))

    return params.toString()
  }

  #setDebounce(source, delay, callback, message) {
    // Clear existing debounce for this source
    this.#clearDebounce(source)

    // Set new debounce
    const timeout = setTimeout(callback, delay)
    this.#debounces.set(source, { timeout, message })
  }

  #clearDebounce(source) {
    const debounce = this.#debounces.get(source)
    if (debounce) {
      clearTimeout(debounce.timeout)
      this.#debounces.delete(source)
    }
  }

  // Batch any pending debounced messages with this one so they are sent in
  // the order they were triggered; a firing debounce keeps its own place
  #flushDebounced(message, source = null) {
    const messages = []

    for (const [pending, { timeout, message: debouncedMessage }] of this.#debounces) {
      clearTimeout(timeout)
      messages.push(pending === source ? message : debouncedMessage)

      // Its update goes out with this message, so this message's reply answers it
      if (pending !== source) {
        this.#loading.mark(pending)
      }
    }

    if (!this.#debounces.has(source)) {
      messages.push(message)
    }
    this.#debounces.clear()

    return { messages }
  }
}
