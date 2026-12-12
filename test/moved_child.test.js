import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import { Application } from '@hotwired/stimulus'

const createdSubscriptions = []
const sentMessages = []
const cableConnection = {
  active: true,
  reopen: vi.fn(),
  open: vi.fn(),
  isActive() { return this.active },
  events: { open: vi.fn(), message: vi.fn(), close: vi.fn() },
}

vi.mock('@rails/actioncable', () => ({
  createConsumer: () => ({
    connection: cableConnection,
    subscriptions: {
      create(params, handlers) {
        const subscription = {
          params,
          handlers,
          send(message) { sentMessages.push({ params, message }); return true },
          unsubscribe() { this.unsubscribed = true },
        }
        createdSubscriptions.push(subscription)
        return subscription
      },
    },
  }),
}))

vi.mock('@isometriks/live_cable/subscriptions', async () => import('../app/assets/javascript/subscriptions.js'))

const { default: LiveController } = await import('../app/assets/javascript/controllers/live_controller.js')
const { default: DOM } = await import('../app/assets/javascript/dom.js')

const tick = () => new Promise(resolve => setTimeout(resolve, 0))
const handlersFor = (id) => createdSubscriptions.findLast(s => s.params.id === id).handlers

let application

beforeEach(() => {
  application = Application.start()
  application.register('live', LiveController)
})

afterEach(() => {
  application.stop()
})

describe('a child its parent moves while the child waits on a reply', () => {
  // A list of threads, each an inline child with an unbound comment box
  const thread = (key, posts) =>
    `<div live-id="thread-${key}" live-component="thread" live-actions='["post"]'>` +
    `<form live-form="post"><textarea name="body"></textarea>` +
    `<button live-disable-with="Posting...">Post</button></form><p>${posts} posts</p></div>`
  const threads = (order) =>
    `<div live-id="threads" live-component="threads"><ul>` +
    order.map(key => `<li live-key="${key}"><LiveCable child-live-id="thread/thread-${key}"></LiveCable></li>`).join('') +
    `</ul></div>`

  // The same list sent as a keyed loop, so a render that only reorders it carries row ops
  const threadRows = (order) => ({ t: 0, r: order.map(key => [key, `<LiveCable child-live-id="thread/thread-${key}"></LiveCable>`]), k: order })
  const structured = (order) => ['<div live-id="threads" live-component="threads"><ul>', threadRows(order), '</ul></div>']
  const rowStatics = { 0: ['<li live-key="', '">', '</li>'] }

  async function mountThreads({ keyed = false } = {}) {
    document.body.innerHTML = '<div id="threads-host"></div>'
    const host = document.getElementById('threads-host')
    host.innerHTML = `<div live-id="threads" live-component="threads"><ul>` +
      ['a', 'b', 'c'].map(key => `<li live-key="${key}">${thread(key, 0)}</li>`).join('') + `</ul></div>`
    DOM.mutate(host)
    await tick()

    const children = Object.fromEntries(['a', 'b', 'c'].map(key => [`thread/thread-${key}`, { h: "thread", p: [thread(key, 0)] }]))
    const parts = keyed ? { p: structured(['a', 'b', 'c']), s: rowStatics } : { p: [threads(['a', 'b', 'c'])] }
    handlersFor('threads').received({ _refresh: { h: 'threads', ...parts, c: children }, _reply: false, _subscribed: true })
    for (const key of ['a', 'b', 'c']) {
      handlersFor(`thread-${key}`).connected()
      handlersFor(`thread-${key}`).received({ _status: 'subscribed' })
    }
    await tick()
  }

  const child = (key) => document.querySelector(`[data-live-id-value="thread-${key}"]`)

  async function submit(key, text) {
    child(key).querySelector('textarea').value = text
    child(key).querySelector('form').requestSubmit()
    await tick()
  }

  it('clears what was posted on the reply to the form', async () => {
    await mountThreads()
    await submit('c', 'Great point')
    expect(child('c').querySelector('form').hasAttribute('live-loading')).toBe(true)

    handlersFor('thread-c').received({ _refresh: { h: 'thread', p: [thread('c', 1)] }, _reply: true })
    await tick()

    expect(child('c').querySelector('p').textContent).toBe('1 posts')
    expect(child('c').querySelector('textarea').value).toBe('')
  })

  it("clears what was posted on the reply after the parent's render moved the child", async () => {
    await mountThreads()
    await submit('c', 'Great point')

    // The parent's reply to its own Reverse, which moves the child's row
    handlersFor('threads').received({ _refresh: { h: 'threads', p: [threads(['c', 'b', 'a'])] }, _reply: true })
    await tick()
    expect(document.querySelector('li').getAttribute('live-key')).toBe('c')

    handlersFor('thread-c').received({ _refresh: { h: 'thread', p: [thread('c', 1)] }, _reply: true })
    await tick()

    expect(child('c').querySelector('p').textContent).toBe('1 posts')
    expect(child('c').querySelector('textarea').value).toBe('')
  })

  it("clears what was posted on the reply after the parent's render prepended a thread", async () => {
    await mountThreads()
    await submit('a', 'Great point')

    // The parent's reply prepends a thread; morphdom moves every keyed row after it
    handlersFor('threads').received({
      _refresh: { h: 'threads', p: [threads(['d', 'a', 'b', 'c'])], c: { 'thread/thread-d': { h: 'thread', p: [thread('d', 0)] } } },
      _reply: true,
    })
    await tick()
    expect(document.querySelector('li').getAttribute('live-key')).toBe('d')

    handlersFor('thread-a').received({ _refresh: { h: 'thread', p: [thread('a', 1)] }, _reply: true })
    await tick()

    expect(child('a').querySelector('p').textContent).toBe('1 posts')
    expect(child('a').querySelector('textarea').value).toBe('')
  })

  it("keeps what was typed until its own reply when the parent's reply moves its row in place", async () => {
    await mountThreads({ keyed: true })
    await submit('c', 'Great point')
    const list = document.querySelector('ul')
    // A rebuild and morph of the parent would take this off again
    list.setAttribute('data-touched', '')

    handlersFor('threads').received({ _refresh: { h: 'threads', p: [null, { o: [['m', 'c', null]] }, null] }, _reply: true })
    await tick()

    expect(document.querySelector('li').getAttribute('live-key')).toBe('c')
    expect(list.hasAttribute('data-touched')).toBe(true)
    expect(child('c').querySelector('textarea').value).toBe('Great point')
    expect(child('c').querySelector('button').disabled).toBe(true)

    handlersFor('thread-c').received({ _refresh: { h: 'thread', p: [thread('c', 1)] }, _reply: true })
    await tick()

    expect(child('c').querySelector('p').textContent).toBe('1 posts')
    expect(child('c').querySelector('textarea').value).toBe('')
    expect(child('c').querySelector('button').disabled).toBe(false)
  })

  it("keeps the Post button disabled after the parent's render moved the child", async () => {
    await mountThreads()
    await submit('c', 'Great point')
    expect(child('c').querySelector('button').disabled).toBe(true)

    handlersFor('threads').received({ _refresh: { h: 'threads', p: [threads(['c', 'b', 'a'])] }, _reply: true })
    await tick()

    expect(child('c').querySelector('button').disabled).toBe(true)
  })
})

describe('a form with controls named "form", rendered while another message is in flight', () => {
  // A tax filing page: which form to file is a radio group named "form"
  const filing = (choices, filed) =>
    `<div live-id="filing" live-component="filing" live-actions='["save","check"]'>` +
    `<form>${choices}</form>` +
    `<button live-action="save" id="save">Save</button><button live-action="check" id="check">Check</button>` +
    `<p>${filed} saved</p></div>`

  async function mountFiling(choices) {
    document.body.innerHTML = filing(choices, 0)
    DOM.mutate(document.body)
    await tick()
    const handlers = handlersFor('filing')
    handlers.received({ _refresh: { h: 'filing', p: [filing(choices, 0)] }, _reply: false, _subscribed: true })
    handlers.connected()
    return handlers
  }

  async function saveThenCheck(choices) {
    const handlers = await mountFiling(choices)
    const saved = vi.fn()
    document.addEventListener('saved', saved)
    document.getElementById('save').click()
    document.getElementById('check').click()
    await tick()

    let error = null
    try {
      // Save's reply, while Check is still in flight
      handlers.received({ _refresh: { h: 'filing', p: [filing(choices, 1)] }, _reply: true, _events: [{ name: 'saved', detail: {} }] })
    } catch (e) {
      error = e
    }
    document.removeEventListener('saved', saved)

    return { error, saved, text: document.querySelector('p').textContent }
  }

  it('takes the reply and fires its event with radios named "kind"', async () => {
    const result = await saveThenCheck('<input type="radio" name="kind" value="w2"><input type="radio" name="kind" value="1099">')

    expect(result.error).toBe(null)
    expect(result.text).toBe('1 saved')
    expect(result.saved).toHaveBeenCalledTimes(1)
  })

  it('takes the reply and fires its event with radios named "form"', async () => {
    const result = await saveThenCheck('<input type="radio" name="form" value="w2"><input type="radio" name="form" value="1099">')

    expect(result.error).toBe(null)
    expect(result.text).toBe('1 saved')
    expect(result.saved).toHaveBeenCalledTimes(1)
  })
})
