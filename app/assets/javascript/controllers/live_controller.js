import { Controller } from "@hotwired/stimulus"
import SubscriptionManager from "@isometriks/live_cable/subscriptions"
import LoadingState from "@isometriks/live_cable/loading"
import VisibleElements from "@isometriks/live_cable/visible"

export default class extends Controller {
  /**
   * Asks the question in a live-confirm attribute. Replace it to use a dialog
   * of your own; it may return a promise.
   * @type {(message: string, element: Element) => boolean|Promise<boolean>}
   */
  static confirm = (message) => window.confirm(message)

  static targets = ['visible']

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
  #visible = new VisibleElements(this.element, { ready: () => this.#subscription?.confirmed ?? false })
  #questions = new WeakSet()
  // One entry per message in flight, in the order their replies come
  #movesFocus = []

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
      this.#movesFocus.push(true)
    }

    // Reconnected after a morph moved the element: the reset in disconnect
    // left its pending elements without the renders they skipped
    if (this.#wasLoading) {
      this.#wasLoading = false
      this.#subscription.catchUp()
    }
  }

  visibleTargetConnected(element) {
    this.#visible.observe(element)
  }

  visibleTargetDisconnected(element) {
    this.#visible.unobserve(element)
  }

  actionsValueChanged() {
    this.actionsValue.forEach((action) => {
      this[`action_$${action}`] = ({ type, params, currentTarget }) => {
        this.#confirmed([currentTarget], () => {
          this.sendCall(action, this.#convertKeysToSnakeCase(params), currentTarget, {
            movesFocus: type !== 'live:visible',
          })
        })
      }

      this[`form_$${action}`] = ({ params: { debounce, ...values }, currentTarget, submitter }) => {
        // Read before the question: a render may change the fields before the answer
        const params = this.#formParams(currentTarget, values, submitter)

        this.#confirmed([submitter, currentTarget], (asked) => {
          const latestParams = () => asked ? params : this.#formParams(currentTarget, values, submitter)
          this.#form(action, currentTarget, params, debounce, latestParams)
        })
      }
    })
  }

  // The first element with live-confirm asks; without a question, proceed runs
  // at once. It is told whether a question was asked.
  #confirmed(elements, proceed) {
    const element = elements.find((candidate) => candidate?.hasAttribute('live-confirm'))
    const question = element?.getAttribute('live-confirm')

    if (!question) {
      proceed(false)
      return
    }

    // A second click while its question is still open
    if (this.#questions.has(element)) {
      return
    }

    const answer = this.constructor.confirm(question, element)

    if (typeof answer?.then === 'function') {
      this.#questions.add(element)
      answer.then((confirmed) => {
        this.#questions.delete(element)

        if (confirmed && this.element.isConnected) {
          proceed(true)
        }
      }, (error) => {
        this.#questions.delete(element)
        throw error
      })
    } else if (answer) {
      proceed(true)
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
    this.#movesFocus = []
    this.#loading?.reset()
  }

  sendCall(action, params = {}, trigger = null, { movesFocus = true } = {}) {
    this.#movesFocus.push(movesFocus)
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
    const finished = this.#loading?.finish() ?? false
    this.#movesFocus.shift()

    if (finished) {
      // After the reply this is called for has changed the page
      queueMicrotask(() => this.#visible.recheck())
    }

    return finished
  }

  // Called by the subscription after a render that answers no message, and
  // once it is confirmed
  rendered() {
    this.#visible.recheck()
  }

  // Called by the subscription when messages were lost with their socket
  messagesLost() {
    this.#visible.forget()
  }

  // Whether the next reply may focus a live-focus element: not when it answers
  // scrolling (live-visible) or typing (live-reactive)
  get movesFocus() {
    return this.#movesFocus[0] ?? false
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
    this.#movesFocus = []
    this.#loading?.reset()
  }

  // The loading state gave up waiting for a reply. Anything still held for a
  // reconnect is dropped with it, so a message the page has said didn't go
  // through can't go through later - the user would click again, and it
  // would run twice. A message already sent can't be recalled; the event
  // says how many were dropped so the page can word its message.
  #stalled() {
    const discarded = this.#subscription?.discardPending() ?? 0

    this.#movesFocus = []
    this.#visible.forget()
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
    this.#movesFocus.push(false)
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

  #form(action, formEl, params, debounce, latestParams) {
    if (debounce) {
      this.#setDebounce(formEl, debounce, () => {
        this.#sendForm(action, formEl, latestParams())
      }, this.#callMessage(params, action))
    } else {
      this.#clearDebounce(formEl)
      this.#sendForm(action, formEl, params)
    }
  }

  sendForm(action, formEl, values = {}, submitter = null) {
    this.#clearDebounce(formEl)
    this.#sendForm(action, formEl, this.#formParams(formEl, values, submitter))
  }

  // params come serialized: the loading state disables controls
  // (live-disable-with), which FormData leaves out
  #sendForm(action, formEl, params) {
    this.#movesFocus.push(true)
    this.#loading.start(formEl)

    this.#subscription.send(
      this.#flushDebounced(this.#callMessage(params, action), formEl)
    )
  }

  #formParams(formEl, values, submitter) {
    const params = new URLSearchParams()
    // A debounced send may find the button gone from the form, or no longer a
    // submit button, which FormData refuses
    const button = submitter?.form === formEl && ['submit', 'image'].includes(submitter.type) ? submitter : null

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
