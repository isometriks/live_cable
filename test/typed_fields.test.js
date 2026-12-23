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
    rendered() {},
    messagesLost() {},
    movesFocus: true,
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

    it("shows a row another user changed while a form around the list was saving", () => {
      const { id, element } = rootElement('sheet')
      const sheet = mount(element)
      sheet.handlers.received({
        _refresh: {
          h: 'sheet',
          p: [`<div live-id="${id}" live-component="sheet"><form live-form="save_all"><ul>`,
            { t: 0, r: [['a', 'a', '1'], ['b', 'b', '1']], k: ['a', 'b'] },
            '</ul><button>Save all</button></form></div>'],
          s: { 0: ['<li live-key="', '"><input name="qty_', '" value="', '"></li>'] },
        },
        _reply: false,
        _subscribed: true,
      })
      sheet.handlers.connected()
      const qty = (key) => element.querySelector(`[name=qty_${key}]`)
      qty('a').value = '3'
      sheet.send(element.querySelector('form'))

      // Row b changes while the save is in flight; the loading form is left as it was
      sheet.handlers.received({ _refresh: { h: 'sheet', p: [null, { o: [['u', 'b', { 2: '5' }]] }, null] }, _reply: false })
      expect(qty('b').value).toBe('1')

      // The save's reply changes row a only
      sheet.handlers.received({ _refresh: { h: 'sheet', p: [null, { o: [['u', 'a', { 2: '3' }]] }, null] }, _reply: true })

      expect(qty('a').value).toBe('3')
      expect(qty('b').value).toBe('5')
    })

    it("clears a submitted form in a component inside a live-ignore element when the reply only adds a row", () => {
      const frame = document.createElement('turbo-frame')
      frame.setAttribute('live-ignore', '')
      document.body.appendChild(frame)
      const { id, element } = rootElement('comments')
      frame.appendChild(element)
      const comments = mount(element)
      comments.handlers.received({
        _refresh: {
          h: 'comments',
          p: [`<div live-id="${id}" live-component="comments"><ul>`, { t: 0, r: [['1', 'First']], k: ['1'] },
            '</ul><form live-form="create"><textarea name="body"></textarea><button>Post</button></form></div>'],
          s: { 0: ['<li live-key="', '">', '</li>'] },
        },
        _reply: false,
        _subscribed: true,
      })
      comments.handlers.connected()
      element.querySelector('textarea').value = 'Second!'
      comments.send(element.querySelector('form'))

      comments.handlers.received({ _refresh: { h: 'comments', p: [null, { o: [['a', '2', ['2', 'Second!']]] }, null] }, _reply: true })

      expect(element.querySelectorAll('li')).toHaveLength(2)
      expect(element.querySelector('textarea').value).toBe('')
    })

    describe('with a form whose new-row field sits in the table, tied to it with form=', () => {
      function mountTable() {
        const { id, element } = rootElement('table')
        const table = mount(element)
        table.handlers.received({
          _refresh: {
            h: 'table',
            p: [`<div live-id="${id}" live-component="table"><form id="new-row-${id}" live-form="create"><button>Add</button></form><table><tbody>`,
              { t: 0, r: [['1', 'Row zero']], k: ['1'] },
              `<tr><td><input name="name" form="new-row-${id}"></td></tr></tbody></table><button id="star-${id}">Star</button></div>`],
            s: { 0: ['<tr id="', '"><td>', '</td></tr>'] },
          },
          _reply: false,
          _subscribed: true,
        })
        table.handlers.connected()
        const field = () => element.querySelector('[name=name]')
        const rows = () => element.querySelectorAll('tr[id]')
        return { ...table, element, field, rows, star: element.querySelector(`#star-${id}`), form: element.querySelector('form') }
      }

      it("keeps the field through an earlier reply that only changes rows, and clears it on the form's own", () => {
        const table = mountTable()
        table.send(table.star)
        table.field().focus()
        table.field().value = 'Row one'
        table.send(table.form)

        table.handlers.received({ _refresh: { h: 'table', p: [null, { o: [['u', '1', { 1: 'Row zero *' }]] }, null] }, _reply: true })

        expect(table.controller.isLoading).toBe(true)
        expect(table.field().value).toBe('Row one')

        table.handlers.received({ _refresh: { h: 'table', p: [null, { o: [['a', '2', ['2', 'Row one']]] }, null] }, _reply: true })

        expect(table.controller.isLoading).toBe(false)
        expect(table.rows()).toHaveLength(2)
        expect(table.field().value).toBe('')
      })

      it('clears the focused field on the reply to its form when the reply only adds a row', () => {
        const table = mountTable()
        table.field().focus()
        table.field().value = 'Row one'
        table.send(table.form)

        table.handlers.received({ _refresh: { h: 'table', p: [null, { o: [['a', '2', ['2', 'Row one']]] }, null] }, _reply: true })

        expect(table.rows()).toHaveLength(2)
        expect(table.field().value).toBe('')
      })
    })

    it("keeps a focused search box's text when the reply to its update only changes the results", () => {
      const { id, element } = rootElement('search')
      const search = mount(element)
      search.handlers.received({
        _refresh: {
          h: 'search',
          p: [`<div live-id="${id}" live-component="search"><input name="query" live-reactive><ul>`,
            { t: 0, r: [['1', 'apple']], k: ['1'] }, '</ul></div>'],
          s: { 0: ['<li live-key="', '">', '</li>'] },
        },
        _reply: false,
        _subscribed: true,
      })
      search.handlers.connected()
      const query = element.querySelector('input')
      query.focus()
      query.value = 'widg'
      search.send(query, { messages: [{ _action: '_reactive', name: 'query', value: 'widg' }] }, { disable: false })
      // Typed on while the update was on its way
      query.value = 'widget'

      search.handlers.received({ _refresh: { h: 'search', p: [null, { o: [['d', '1'], ['a', '2', ['2', 'widget']]] }, null] }, _reply: true })

      expect(element.querySelector('li').textContent).toBe('widget')
      expect(query.value).toBe('widget')
      expect(document.activeElement).toBe(query)
    })

    it('gives an unbound checkbox and select outside the rows their markup on a reply, and leaves them on a broadcast', () => {
      const { id, element } = rootElement('inbox')
      const inbox = mount(element)
      inbox.handlers.received({
        _refresh: {
          h: 'inbox',
          p: [`<div live-id="${id}" live-component="inbox"><input type="checkbox" name="all"><select name="bulk"><option value="">Bulk action</option><option value="archive">Archive</option></select><ul>`,
            { t: 0, r: [['1', 'One'], ['2', 'Two']], k: ['1', '2'] }, '</ul></div>'],
          s: { 0: ['<li live-key="', '"><button>', '</button></li>'] },
        },
        _reply: false,
        _subscribed: true,
      })
      inbox.handlers.connected()
      const all = element.querySelector('[name=all]')
      const bulk = element.querySelector('[name=bulk]')
      all.checked = true
      bulk.value = 'archive'

      inbox.handlers.received({ _refresh: { h: 'inbox', p: [null, { o: [['u', '2', { 1: 'Two!' }]] }, null] }, _reply: false })

      expect([all.checked, bulk.value]).toEqual([true, 'archive'])

      inbox.send(element.querySelector('li button'))
      inbox.handlers.received({ _refresh: { h: 'inbox', p: [null, { o: [['u', '1', { 1: 'One!' }]] }, null] }, _reply: true })

      expect(element.querySelector('li').textContent).toBe('One!')
      expect([all.checked, bulk.value]).toEqual([false, ''])
    })
  })
})

describe('live-focus', () => {
  const pad = (id, field) => `<div live-id="${id}" live-component="pad"><button>Edit</button>${field}</div>`

  function mountPad(field = '') {
    const { id, element } = rootElement('pad')
    const probe = mount(element)
    const render = (reply, html) => probe.handlers.received({ _refresh: { h: 'pad', p: [pad(id, html)] }, _reply: reply })
    render(false, field)
    probe.handlers.connected()
    element.querySelector('button').focus()
    return { ...probe, element, render }
  }

  it('focuses an element the reply adds', () => {
    const { element, render, send } = mountPad()
    send(element.querySelector('button'))

    render(true, '<input name="title" live-focus>')

    expect(document.activeElement).toBe(element.querySelector('input'))
  })

  it('leaves focus alone in a render that answers nothing here', () => {
    const { element, render } = mountPad()

    render(false, '<input name="title" live-focus>')

    expect(document.activeElement).toBe(element.querySelector('button'))
  })

  it('leaves focus alone when the element was there already', () => {
    const { element, render, send } = mountPad('<input name="title" live-focus>')
    send(element.querySelector('button'))

    render(true, '<input name="title" live-focus><p>Saved</p>')

    expect(document.activeElement).toBe(element.querySelector('button'))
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

describe("a child in a parent's reply that only changes rows", () => {
  function mountOrder() {
    const { id, element } = rootElement('order')
    const parent = mount(element)
    const childId = `address/${id}`
    parent.handlers.received({
      _refresh: {
        h: 'order',
        p: [`<div live-id="${id}" live-component="order"><form live-form="add"><input name="item">`, placeholder(childId), '<button>Add</button></form><ul>',
          { t: 0, r: [['1', 'Tea']], k: ['1'] }, '</ul></div>'],
        s: { 0: ['<li live-key="', '">', '</li>'] },
        c: { [childId]: { h: 'address', p: [`<div live-id="${id}" live-component="address"><fieldset><input name="street"><input type="checkbox" name="gift"></fieldset></div>`] } },
      },
      _reply: false,
      _subscribed: true,
    })
    parent.handlers.connected()
    const reply = () => parent.handlers.received({ _refresh: { h: 'order', p: [null, null, null, { o: [['a', '2', ['2', 'Cake']]] }, null] }, _reply: true })
    return { ...parent, element, reply, field: (name) => element.querySelector(`[name=${name}]`) }
  }

  it("clears a child's fields inside the parent's form on the reply to the form's submit", () => {
    const order = mountOrder()
    order.field('item').value = 'Cake'
    order.field('street').value = '1 Main St'
    order.field('gift').checked = true
    order.send(order.element.querySelector('form'))

    order.reply()

    expect(order.element.querySelectorAll('li')).toHaveLength(2)
    expect([order.field('item').value, order.field('street').value, order.field('gift').checked]).toEqual(['', '', false])
  })

  it("keeps a child's field inside the parent's form while the child's own update for it is on its way", () => {
    const order = mountOrder()
    const child = mount(order.element.querySelector('[data-live-component-value=address]'))
    child.handlers.connected()
    order.send(order.element.querySelector('form'))
    const street = order.field('street')
    street.focus()
    street.value = '1 Main St'
    child.send(street, { messages: [{ _action: '_reactive', name: 'street', value: '1 Main St' }] }, { disable: false })

    order.reply()

    expect(order.element.querySelectorAll('li')).toHaveLength(2)
    expect(order.field('street').value).toBe('1 Main St')
  })

  it("keeps a child's fields inside the parent's form while a child trigger holding them waits on its own reply", () => {
    const order = mountOrder()
    const child = mount(order.element.querySelector('[data-live-component-value=address]'))
    child.handlers.connected()
    order.send(order.element.querySelector('form'))
    order.field('gift').checked = true
    child.send(order.element.querySelector('fieldset'))

    order.reply()

    expect(order.element.querySelectorAll('li')).toHaveLength(2)
    expect(order.field('gift').checked).toBe(true)
  })

  it("leaves a child's fields alone on the reply to anything else", () => {
    const order = mountOrder()
    const button = document.createElement('button')
    order.element.appendChild(button)
    order.field('street').value = '1 Main St'
    order.field('gift').checked = true
    order.send(button)

    order.reply()

    expect(order.element.querySelectorAll('li')).toHaveLength(2)
    expect([order.field('street').value, order.field('gift').checked]).toEqual(['1 Main St', true])
  })
})

describe("a child whose own reply only changed rows", () => {
  it("is left as it is by the parent's next render, a box ticked since included", () => {
    const { id, element } = rootElement('page')
    const parent = mount(element)
    const childId = `pins/${id}`
    parent.handlers.received({
      _refresh: {
        h: 'page',
        p: [`<div live-id="${id}" live-component="page"><h1>`, 'Pins', '</h1>', placeholder(childId), '</div>'],
        c: {
          [childId]: {
            h: 'pins',
            p: [`<div live-id="${id}" live-component="pins"><input type="checkbox" name="mine"><ul>`, { t: 0, r: [['1', 'One']], k: ['1'] }, '</ul><button>Pin</button></div>'],
            s: { 0: ['<li live-key="', '">', '</li>'] },
          },
        },
      },
      _reply: false,
      _subscribed: true,
    })
    parent.handlers.connected()
    const child = mount(element.querySelector('[data-live-component-value=pins]'))
    child.handlers.connected()
    child.send(element.querySelector('button'))
    child.handlers.received({ _refresh: { h: 'pins', p: [null, { o: [['a', '2', ['2', 'Two']]] }, null] }, _reply: true })
    element.querySelector('[name=mine]').checked = true

    parent.handlers.received({ _refresh: { h: 'page', p: [null, 'All pins', null, null, null] }, _reply: false })

    expect(element.querySelector('h1').textContent).toBe('All pins')
    expect(element.querySelectorAll('li')).toHaveLength(2)
    expect(element.querySelector('[name=mine]').checked).toBe(true)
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

// A comment form whose "Reply to" link sets a hidden parent_id with a script
describe('a hidden field in the form a row-only reply answers', () => {
  function mountComments() {
    const { id, element } = rootElement('comments')
    const comments = mount(element)
    comments.handlers.received({
      _refresh: {
        h: 'comments',
        p: [`<div live-id="${id}" live-component="comments"><h2>`, 'Comments', '</h2><ul>',
          { t: 0, r: [['1', 'First']], k: ['1'] },
          '</ul><form live-form="post"><input type="hidden" name="parent_id" value=""><textarea name="body"></textarea><button>Post</button></form></div>'],
        s: { 0: ['<li live-key="', '">', '</li>'] },
      },
      _reply: false,
      _subscribed: true,
    })
    comments.handlers.connected()
    return { ...comments, element, field: (name) => element.querySelector(`[name=${name}]`) }
  }

  function post(comments, reply) {
    comments.field('parent_id').value = '1' // set by the Reply link's script
    comments.field('body').value = 'Agreed'
    comments.send(comments.element.querySelector('form'))
    comments.handlers.received(reply)
  }

  it('takes the server value on a reply that only appends a row', () => {
    const comments = mountComments()
    post(comments, { _refresh: { h: 'comments', p: [null, null, null, { o: [['a', '2', ['2', 'Agreed']]] }, null] }, _reply: true })

    expect(comments.element.querySelectorAll('li')).toHaveLength(2)
    expect(comments.field('body').value).toBe('')
    expect(comments.field('parent_id').value).toBe('')
  })

  it('takes the server value when the reply also changes markup outside the rows', () => {
    const comments = mountComments()
    post(comments, { _refresh: { h: 'comments', p: [null, '2 comments', null, { o: [['a', '2', ['2', 'Agreed']]] }, null] }, _reply: true })

    expect(comments.element.querySelectorAll('li')).toHaveLength(2)
    expect(comments.field('body').value).toBe('')
    expect(comments.field('parent_id').value).toBe('')
  })

  it('takes the server value in a row inserted in place, on a later reply that only changes rows', () => {
    const comments = mountComments()
    comments.handlers.received({
      _refresh: { h: 'comments', p: [null, null, null, { o: [['a', '2', ['2', '<input type="hidden" name="vote" value="0">Second']]] }, null] },
      _reply: false,
    })
    const vote = comments.element.querySelector('li[live-key="2"] [name=vote]')
    vote.value = '1' // set by a rating widget's script

    post(comments, { _refresh: { h: 'comments', p: [null, null, null, { o: [['a', '3', ['3', 'Agreed']]] }, null] }, _reply: true })

    expect(comments.element.querySelectorAll('li')).toHaveLength(3)
    expect(vote.value).toBe('0')
  })
})
