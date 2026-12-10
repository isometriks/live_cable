// What a render does to fields the user typed into, with a real loading state
import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import LoadingState from '../app/assets/javascript/loading.js'

const sentMessages = []
const createdSubscriptions = []
const socket = { open: true }
const actionCableEvents = { open: vi.fn(), message: vi.fn(), close: vi.fn() }
const cableConnection = {
  active: true,
  reopen: vi.fn(),
  open: vi.fn(),
  isActive() { return this.active },
  events: actionCableEvents,
}

vi.mock('@rails/actioncable', () => ({
  createConsumer: () => ({
    connection: cableConnection,
    subscriptions: {
      create(params, handlers) {
        const subscription = {
          params,
          handlers,
          unsubscribed: false,
          send(message) {
            if (!socket.open) return false
            sentMessages.push(message)
            return true
          },
          unsubscribe() { this.unsubscribed = true },
        }
        createdSubscriptions.push(subscription)
        return subscription
      },
    },
  }),
}))

const subscriptionManager = (await import('../app/assets/javascript/subscriptions.js')).default

let sequence = 0

// A controller stand-in around a real LoadingState, as in subscriptions.test.js
function mount(element, defaults = '') {
  const id = element.getAttribute('data-live-id-value')
  const component = element.getAttribute('data-live-component-value')
  const loading = new LoadingState(element)
  const controller = {
    element,
    statusValue: 'disconnected',
    finishLoading: () => loading.finish(),
    resetLoading: () => loading.reset(),
    get isLoading() { return loading.active },
    get inFlight() { return loading.inFlight },
  }
  const subscription = subscriptionManager.subscribe(id, component, defaults, controller)

  return {
    controller,
    subscription,
    handlers: createdSubscriptions.at(-1).handlers,
    start(trigger, options) { loading.start(trigger, options) },
    mark(element) { loading.mark(element) },
    send(trigger, message = { messages: [{ _action: 'go' }] }, options) {
      loading.start(trigger, options)
      subscription.send(message)
    },
  }
}

function rootElement(component) {
  const id = `probe-${++sequence}`
  const element = document.createElement('div')
  element.setAttribute('data-live-id-value', id)
  element.setAttribute('data-live-component-value', component)
  document.body.appendChild(element)
  return { id, element }
}

const placeholder = (liveId) => `<LiveCable child-live-id="${liveId}"></LiveCable>`

beforeEach(() => {
  vi.useFakeTimers()
  sentMessages.length = 0
  socket.open = true
  document.body.innerHTML = ''
})

afterEach(() => {
  vi.useRealTimers()
})

describe('a field the user typed into and left', () => {
  // An invoice line: description is plain, price is live-reactive (for a live total)
  const line = (id, price, total) =>
    `<div live-id="${id}" live-component="line"><form live-form="save">` +
    `<input name="description"><input name="price" value="${price}" live-reactive>` +
    `<button>Save</button></form><p>${total}</p></div>`

  function mountLine() {
    const { id, element } = rootElement('line')
    const probe = mount(element)
    const render = (extra, price, total) =>
      probe.handlers.received({ _refresh: { h: 'line', p: [line(id, price, total)] }, ...extra })
    render({ _reply: false, _subscribed: true }, '', '$0')
    probe.handlers.connected()
    return {
      ...probe,
      render,
      description: () => element.querySelector('[name=description]'),
      price: () => element.querySelector('[name=price]'),
      button: () => element.querySelector('button'),
    }
  }

  it("keeps a typed description through the reply to the price field's live-reactive update", () => {
    const form = mountLine()
    form.description().value = 'Widget'
    form.price().value = '12'
    form.price().focus()
    form.send(form.price(), { messages: [{ _action: '_reactive', name: 'price', value: '12' }] }, { disable: false })

    form.render({ _reply: true }, '12', '$12')

    expect(form.price().value).toBe('12')
    expect(form.description().value).toBe('Widget')
  })

  it('keeps a typed description through the reply to a live-action button inside the form', () => {
    const form = mountLine()
    form.description().value = 'Widget'
    form.send(form.button())

    form.render({ _reply: true }, '', '$0 (recalculated)')

    expect(form.description().value).toBe('Widget')
  })

  // A live-reactive search box the server doesn't render a value for
  const search = (id, results) =>
    `<div live-id="${id}" live-component="search"><input name="query" live-reactive live-debounce="300">` +
    `<ul>${results}</ul><button>Filter</button></div>`

  it('keeps what was typed into a live-reactive field left before its own reply arrived', () => {
    const { id, element } = rootElement('search')
    const probe = mount(element)
    const render = (extra, results) => probe.handlers.received({ _refresh: { h: 'search', p: [search(id, results)] }, ...extra })
    render({ _reply: false, _subscribed: true }, '')
    probe.handlers.connected()

    const query = element.querySelector('input')
    query.focus()
    query.value = 'widg'
    probe.send(query, { messages: [{ _action: '_reactive', name: 'query', value: 'widg' }] }, { disable: false })
    // The user moves on before the results come back
    element.querySelector('button').focus()

    render({ _reply: true }, '<li>widget</li>')

    expect(element.querySelector('input').value).toBe('widg')
  })

  it('the same field keeps it when it is still focused', () => {
    const { id, element } = rootElement('search')
    const probe = mount(element)
    const render = (extra, results) => probe.handlers.received({ _refresh: { h: 'search', p: [search(id, results)] }, ...extra })
    render({ _reply: false, _subscribed: true }, '')
    probe.handlers.connected()

    const query = element.querySelector('input')
    query.focus()
    query.value = 'widg'
    probe.send(query, { messages: [{ _action: '_reactive', name: 'query', value: 'widg' }] }, { disable: false })

    render({ _reply: true }, '<li>widget</li>')

    expect(element.querySelector('input').value).toBe('widg')
  })

  // The composer from subscriptions.test.js, with a second button outside the form
  const composer = (id, count) =>
    `<div live-id="${id}" live-component="composer"><form live-form="send">` +
    `<input name="draft"><button>Send</button></form><p>${count} sent</p><button id="star-${id}">Star</button></div>`

  it('clears the submitted form when its reply came while another message was in flight and the last reply is an ack', () => {
    const { id, element } = rootElement('composer')
    const probe = mount(element)
    const render = (extra, count) => probe.handlers.received({ _refresh: { h: 'composer', p: [composer(id, count)] }, ...extra })
    render({ _reply: false, _subscribed: true }, 0)
    probe.handlers.connected()

    element.querySelector('input').value = 'hello'
    probe.send(element.querySelector('form'))
    // A second click before the first reply; its action changes nothing
    probe.send(element.querySelector(`#star-${id}`))

    render({ _reply: true }, 1)
    probe.handlers.received({ _ack: true })

    expect(probe.controller.isLoading).toBe(false)
    expect(element.querySelector('p').textContent).toBe('1 sent')
    expect(element.querySelector('input').value).toBe('')
  })

  it('clears the form on the reply to its submit when the reply only adds a row', () => {
    const { id, element } = rootElement('comments')
    const probe = mount(element)
    probe.handlers.received({
      _refresh: {
        h: 'comments',
        p: [
          `<div live-id="${id}" live-component="comments"><ul>`,
          { t: 0, r: [['1', 'First']], k: ['1'] },
          '</ul><form live-form="create"><textarea name="body"></textarea><button>Post</button></form></div>',
        ],
        s: { 0: ['<li live-key="', '">', '</li>'] },
      },
      _reply: false,
      _subscribed: true,
    })
    probe.handlers.connected()

    element.querySelector('textarea').value = 'Second!'
    probe.send(element.querySelector('form'))

    // The action appends the comment; nothing else in the render changed
    probe.handlers.received({ _refresh: { h: 'comments', p: [null, { o: [['a', '2', ['2', 'Second!']]] }, null] }, _reply: true })

    expect(element.querySelectorAll('li')).toHaveLength(2)
    expect(element.querySelector('textarea').value).toBe('')
  })

  it('clears a debounced field whose update went out with a click, when the action resets it', () => {
    const { id, element } = rootElement('todo')
    const probe = mount(element)
    const todo = (title, items) =>
      `<div live-id="${id}" live-component="todo"><input name="title" value="${title}" live-reactive live-debounce="300">` +
      `<button live-action="add">Add</button><ul>${items}</ul></div>`
    const render = (extra, title, items) => probe.handlers.received({ _refresh: { h: 'todo', p: [todo(title, items)] }, ...extra })
    render({ _reply: false, _subscribed: true }, '', '')
    probe.handlers.connected()

    const input = element.querySelector('input')
    input.value = 'Buy milk'
    const button = element.querySelector('button')
    button.focus()
    // The click flushes the field's pending update into its batch, as the controller does
    probe.start(button)
    probe.mark(input)
    probe.subscription.send({ messages: [{ _action: '_reactive', name: 'title', value: 'Buy milk' }, { _action: 'add', params: '' }] })

    render({ _reply: true }, '', '<li>Buy milk</li>')

    expect(element.querySelector('li').textContent).toBe('Buy milk')
    expect(element.querySelector('input').value).toBe('')
  })

  it('clears a field tied to the submitted form with form= on the reply to the submit', () => {
    const { id, element } = rootElement('sheet')
    const probe = mount(element)
    const sheet = (count) =>
      `<div live-id="${id}" live-component="sheet"><form id="new-row-${id}" live-form="create"></form>` +
      `<table><tr><td><input name="name" form="new-row-${id}"></td></tr></table><p>${count} rows</p></div>`
    const render = (extra, count) => probe.handlers.received({ _refresh: { h: 'sheet', p: [sheet(count)] }, ...extra })
    render({ _reply: false, _subscribed: true }, 0)
    probe.handlers.connected()

    element.querySelector('input').value = 'Row one'
    probe.send(element.querySelector('form'))

    render({ _reply: true }, 1)

    expect(element.querySelector('p').textContent).toBe('1 rows')
    expect(element.querySelector('input').value).toBe('')
  })

  it("keeps an unbound live-reactive field's text when another message's reply comes last", () => {
    const { id, element } = rootElement('search')
    const probe = mount(element)
    const sortable = (results, sort) =>
      `<div live-id="${id}" live-component="search"><input name="query" live-reactive live-debounce="300">` +
      `<ul>${results}</ul><button>Sort ${sort}</button></div>`
    const render = (extra, results, sort) => probe.handlers.received({ _refresh: { h: 'search', p: [sortable(results, sort)] }, ...extra })
    render({ _reply: false, _subscribed: true }, '', 'asc')
    probe.handlers.connected()

    const query = element.querySelector('input')
    query.focus()
    query.value = 'widg'
    probe.send(query, { messages: [{ _action: '_reactive', name: 'query', value: 'widg' }] }, { disable: false })
    // Before the results come back, the user clicks Sort
    element.querySelector('button').focus()
    probe.send(element.querySelector('button'), { messages: [{ _action: 'sort', params: '' }] })

    render({ _reply: true }, '<li>widget</li>', 'asc')
    render({ _reply: true }, '<li>widget</li>', 'desc')

    expect(element.querySelector('button').textContent).toBe('Sort desc')
    expect(query.value).toBe('widg')
  })

  it('keeps a field tied to a submitted form with form= until the form\'s own reply', () => {
    const { id, element } = rootElement('sheet')
    const probe = mount(element)
    const sheet = (stars) =>
      `<div live-id="${id}" live-component="sheet"><form id="new-row-${id}" live-form="create"><button>Add</button></form>` +
      `<table><tr><td><input name="name" form="new-row-${id}"></td></tr></table><button id="star-${id}">Star ${stars}</button></div>`
    const render = (extra, stars) => probe.handlers.received({ _refresh: { h: 'sheet', p: [sheet(stars)] }, ...extra })
    render({ _reply: false, _subscribed: true }, 0)
    probe.handlers.connected()

    // A click on Star, then the row name and Enter before Star's reply
    probe.send(element.querySelector(`#star-${id}`))
    const field = element.querySelector('[name=name]')
    field.focus()
    field.value = 'Row one'
    probe.send(element.querySelector('form'))

    render({ _reply: true }, 1)

    expect(probe.controller.isLoading).toBe(true)
    expect(field.value).toBe('Row one')
  })

  describe('in a keyed list', () => {
    const statics = { 0: ['<li live-key="', '"><form live-form="save"><input name="qty" value="', '"></form>', '</li>'] }

    function mountCart() {
      const { id, element } = rootElement('cart')
      const probe = mount(element)
      const rows = [['a', '1', 'Apple'], ['b', '1', 'Bread']]
      probe.handlers.received({
        _refresh: {
          h: 'cart',
          p: [`<div live-id="${id}" live-component="cart"><ul>`, { t: 0, r: rows, k: ['a', 'b'] }, '</ul><form live-form="note"><input name="note"></form></div>'],
          s: statics,
        },
        _reply: false,
        _subscribed: true,
      })
      probe.handlers.connected()
      return { ...probe, element, row: (key) => element.querySelector(`li[live-key="${key}"]`) }
    }

    it('shows the first of two votes in flight once both replies are in', () => {
      const { id, element } = rootElement('votes')
      const votes = mount(element)
      votes.handlers.received({
        _refresh: {
          h: 'votes',
          p: [`<div live-id="${id}" live-component="votes"><ul>`, { t: 0, r: [['a', '1'], ['b', '1']], k: ['a', 'b'] }, '</ul></div>'],
          s: { 0: ['<li live-key="', '"><button>▲ ', '</button></li>'] },
        },
        _reply: false,
        _subscribed: true,
      })
      votes.handlers.connected()
      const button = (key) => element.querySelector(`li[live-key="${key}"] button`)
      votes.send(button('a'))
      votes.send(button('b'))

      // The first reply leaves the still-waiting buttons alone; the last one catches them up
      votes.handlers.received({ _refresh: { h: 'votes', p: [null, { o: [['u', 'a', { 1: '2' }]] }, null] }, _reply: true })
      votes.handlers.received({ _refresh: { h: 'votes', p: [null, { o: [['u', 'b', { 1: '2' }]] }, null] }, _reply: true })

      expect(button('a').textContent).toBe('▲ 2')
      expect(button('b').textContent).toBe('▲ 2')
    })

    it('gives a field outside the rows the server\'s value on the reply to its form', () => {
      const cart = mountCart()
      cart.row('a').querySelector('input').value = '7'
      cart.element.querySelector('[name=note]').value = 'gift wrap'
      cart.send(cart.element.querySelector('[name=note]').form)

      cart.handlers.received({ _refresh: { h: 'cart', p: [null, { o: [['u', 'b', { 1: '2' }]] }, null] }, _reply: true })

      expect(cart.element.querySelector('[name=note]').value).toBe('')
      expect(cart.row('a').querySelector('input').value).toBe('7')
      expect(cart.row('b').querySelector('input').value).toBe('2')
    })

    it("resets a submitted form's checkbox and select along with its text", () => {
      const cart = mountCart()
      const note = cart.element.querySelector('[name=note]')
      note.insertAdjacentHTML('afterend', '<input type="checkbox" name="gift"><select name="wrap"><option selected>none</option><option>paper</option></select>')
      cart.handlers.received({ _refresh: { h: 'cart', p: [null, null, '</ul><form live-form="note"><input name="note"><input type="checkbox" name="gift"><select name="wrap"><option selected>none</option><option>paper</option></select></form></div>'] }, _reply: false })
      cart.element.querySelector('[name=note]').value = 'gift wrap'
      cart.element.querySelector('[name=gift]').checked = true
      cart.element.querySelector('[name=wrap]').value = 'paper'
      cart.send(cart.element.querySelector('[name=note]').form)

      cart.handlers.received({ _refresh: { h: 'cart', p: [null, { o: [['u', 'b', { 1: '2' }]] }, null] }, _reply: true })

      expect(cart.element.querySelector('[name=note]').value).toBe('')
      expect(cart.element.querySelector('[name=gift]').checked).toBe(false)
      expect(cart.element.querySelector('[name=wrap]').value).toBe('none')
    })
  })
})

describe('after the identity changes', () => {
  afterEach(() => {
    document.head.querySelector('meta[name="live-cable-identity"]')?.remove()
  })

  function identity(digest) {
    let meta = document.head.querySelector('meta[name="live-cable-identity"]')
    if (!meta) {
      meta = document.createElement('meta')
      meta.name = 'live-cable-identity'
      document.head.appendChild(meta)
    }
    meta.content = digest
    subscriptionManager.syncIdentity()
  }

  it('a loading state that ends after the identity changed does not throw', () => {
    identity('alice')
    const { id, element } = rootElement('bell')
    const bell = mount(element, 'blob')
    const render = (extra, count) => bell.handlers.received({
      _refresh: { h: 'bell', p: [`<div live-id="${id}" live-component="bell"><button>Mark read</button><span>`, `${count}`, '</span></div>'] },
      ...extra,
    })
    render({ _reply: false, _subscribed: true }, 3)
    bell.handlers.connected()

    bell.send(element.querySelector('button'))
    // A broadcast render lands while the click is in flight
    bell.handlers.received({ _refresh: { h: 'bell', p: [null, '4', null] }, _reply: false })

    // Sign-in visit with a Turbo morph refresh: the component's element and controller stay
    identity('bob')

    // The reopen closes the socket; the click's reply never comes
    expect(() => bell.handlers.disconnected({ willAttemptReconnect: true })).not.toThrow()
    expect(bell.controller.isLoading).toBe(false)
  })

  it("doesn't keep the previous identity's render through a Turbo morph refresh", () => {
    identity('alice')
    const { id, element } = rootElement('inbox')
    const inbox = mount(element, 'blob')
    inbox.handlers.received({ _refresh: { h: 'inbox', p: [`<div live-id="${id}" live-component="inbox">Alice's mail</div>`] }, _reply: false, _subscribed: true })
    inbox.handlers.connected()

    identity('bob')
    const rendered = document.createElement('div')
    rendered.setAttribute('live-id', id)
    rendered.setAttribute('live-component', 'inbox')
    rendered.setAttribute('live-defaults', 'blob')

    expect(subscriptionManager.keeps(element, rendered)).toBe(false)
  })
})

describe('a child kept out of its parent\'s morph', () => {
  it("clears a child's field inside the parent's form on the reply to the form's submit", () => {
    const { id, element } = rootElement('order')
    const parent = mount(element)
    const childId = `address/${id}`
    const child = { h: 'address', p: [`<div live-id="${id}" live-component="address"><input name="street"></div>`] }

    parent.handlers.received({
      _refresh: {
        h: 'order',
        p: [`<div live-id="${id}" live-component="order"><form live-form="place"><input name="note">`, placeholder(childId), '<button>Place</button></form><p>', '0 orders', '</p></div>'],
        c: { [childId]: child },
      },
      _reply: false,
      _subscribed: true,
    })
    parent.handlers.connected()

    element.querySelector('[name=note]').value = 'ring twice'
    element.querySelector('[name=street]').value = '1 Main St'
    parent.send(element.querySelector('form'))

    // The order is placed; the server re-renders the parent, the child is unchanged
    parent.handlers.received({ _refresh: { h: 'order', p: [null, null, null, '1 order', null] }, _reply: true })

    expect(element.querySelector('p').textContent).toBe('1 order')
    expect(element.querySelector('[name=note]').value).toBe('')
    expect(element.querySelector('[name=street]').value).toBe('')
  })
})

describe("a child's own field in a parent's reply", () => {
  it('keeps what is typed into it while its own update is in flight', () => {
    const { id, element } = rootElement('board')
    const parent = mount(element)
    const childId = `finder/${id}`
    parent.handlers.received({
      _refresh: {
        h: 'board',
        p: [`<div live-id="${id}" live-component="board"><button>Refresh</button><ul>`,
          { t: 0, r: [['a', 'Apple']], k: ['a'] },
          '</ul>', placeholder(childId), '</div>'],
        s: { 0: ['<li live-key="', '">', '</li>'] },
        c: { [childId]: { h: 'finder', p: [`<div live-id="${id}" live-component="finder"><input name="query" live-reactive><p>no results</p></div>`] } },
      },
      _reply: false,
      _subscribed: true,
    })
    parent.handlers.connected()
    const child = mount(element.querySelector('[data-live-component-value=finder]'))
    child.handlers.connected()

    parent.send(element.querySelector('button'))
    const query = element.querySelector('[name=query]')
    query.focus()
    query.value = 'widg'
    child.send(query, { messages: [{ _action: '_reactive', name: 'query', value: 'widg' }] }, { disable: false })

    // The parent's reply only adds a row
    parent.handlers.received({ _refresh: { h: 'board', p: [null, { o: [['a', 'b', ['b', 'Bread']]] }, null, null, null] }, _reply: true })

    expect(element.querySelectorAll('li')).toHaveLength(2)
    expect(element.querySelector('[name=query]').value).toBe('widg')
  })
})
