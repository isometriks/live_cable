import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import { Application } from '@hotwired/stimulus'

const sent = []
const subs = []
const connection = { active: true, open: vi.fn(), reopen: vi.fn(), isActive() { return true }, events: { open() {}, message() {}, close() {} } }
vi.mock('@rails/actioncable', () => ({
  createConsumer: () => ({ connection, subscriptions: { create(params, handlers) {
    const s = { params, handlers, unsubscribe() {}, send(m) { sent.push(m); return true } }
    subs.push(s); return s
  } } }),
}))
const { default: LiveController } = await import('../app/assets/javascript/controllers/live_controller.js')
const { default: DOM } = await import('../app/assets/javascript/dom.js')
const tick = () => new Promise(r => setTimeout(r, 0))
const actions = JSON.stringify(['remove', 'save', 'toggle', 'load', 'edit'])
let n = 0, app, observers
class FakeIO {
  constructor(cb) { this.cb = cb; this.seen = new Map(); observers.push(this) }
  observe(e) { this.seen.set(e, undefined) }
  unobserve(e) { this.seen.delete(e) }
  // As a browser does: reports a target only when its state differs from the last report
  frame(inView) {
    const entries = [...this.seen].filter(([, was]) => was !== inView).map(([target]) => { this.seen.set(target, inView); return { target, isIntersecting: inView } })
    if (entries.length) this.cb(entries)
  }
}
beforeEach(() => { sent.length = 0; subs.length = 0; observers = []; vi.stubGlobal('IntersectionObserver', FakeIO); app = Application.start(); app.register('live', LiveController) })
afterEach(() => { app.stop(); vi.useRealTimers(); vi.unstubAllGlobals(); LiveController.confirm = (m) => window.confirm(m) })

async function mount(inner, id = `x${++n}`, comp = 'c') {
  const html = (i) => `<div live-id="${id}" live-component="${comp}" live-actions='${actions}'>${i}</div>`
  document.body.innerHTML = html(inner)
  DOM.mutate(document.body)
  await tick()
  const sub = subs.at(-1)
  const render = (i, extra = {}) => sub.handlers.received({ _refresh: { h: 't', p: [html(i)] }, _reply: false, ...extra })
  sub.handlers.connected()
  render(inner, { _subscribed: true })
  await tick()
  return { id, html, sub, render, root: document.body.firstElementChild, $: (s) => document.querySelector(s) }
}
const params = () => sent.flatMap(m => m.messages.map(x => `${x._action}?${x.params}`))

describe('live-confirm', () => {
  it('asks once while its question is open', async () => {
    const answers = []; LiveController.confirm = () => new Promise(r => answers.push(r))
    const c = await mount('<button live-action="remove" live-value-id="1" live-confirm="Sure?">x</button>')
    c.$('button').click(); c.$('button').click()
    answers.forEach(a => a(true)); await tick()
    expect(params()).toEqual(['remove?id=1'])
  })
  it('sends a form as it was when the question was asked', async () => {
    let answer; LiveController.confirm = () => new Promise(r => { answer = r })
    const form = (id) => `<form live-form="remove" live-confirm="Delete ${id}?"><input type="hidden" name="id" value="${id}"><button>Delete</button></form>`
    const c = await mount(form('A'))
    c.$('button').click()
    c.render(form('B'))
    answer(true); await tick()
    expect(params()).toEqual(['remove?id=A'])
  })
  it('sends a debounced form as it was when the question was asked', async () => {
    let answer; LiveController.confirm = () => new Promise(r => { answer = r })
    const form = (id) => `<form live-form="remove" live-debounce="100" live-confirm="Delete ${id}?"><input type="hidden" name="id" value="${id}"><button>Delete</button></form>`
    const c = await mount(form('A'))
    vi.useFakeTimers()
    c.$('button').click(); answer(true); await Promise.resolve(); await Promise.resolve()
    c.render(form('B')); vi.advanceTimersByTime(100)
    expect(params()).toEqual(['remove?id=A'])
  })
  it("sends an action's params as they were when the question was asked", async () => {
    let answer; LiveController.confirm = () => new Promise(r => { answer = r })
    const b = (id) => `<button live-action="remove" live-value-id="${id}" live-confirm="Delete ${id}?">x</button>`
    const c = await mount(b('A')); c.$('button').click(); c.render(b('B')); answer(true); await tick()
    expect(params()).toEqual(['remove?id=A'])
  })
  it('asks nothing for a button with a blank question in a form with one', async () => {
    LiveController.confirm = vi.fn(() => true)
    const c = await mount('<form live-form="save" live-confirm="Sure?"><button live-confirm="">Go</button></form>')
    c.$('button').click()
    expect(LiveController.confirm).not.toHaveBeenCalled()
  })
  it('leaves nothing loading or disabled when the answer is no', async () => {
    LiveController.confirm = () => Promise.resolve(false)
    const c = await mount('<form live-form="save" live-confirm="Sure?"><button live-disable-with="..">Go</button></form>')
    c.$('button').click(); await tick()
    expect([c.$('button').disabled, c.$('[live-loading]'), sent.length]).toEqual([false, null, 0])
  })
  it('sends nothing once the component has gone', async () => {
    let answer; LiveController.confirm = () => new Promise(r => { answer = r })
    const c = await mount('<button live-action="remove" live-confirm="Sure?">x</button>')
    c.$('button').click(); c.root.remove(); await tick(); answer(true); await tick()
    expect(sent).toHaveLength(0)
  })
})

describe('live-focus', () => {
  const child = (id, i) => `<div live-id="${id}" live-component="kid" live-actions='${actions}'>${i}</div>`
  const ph = (id) => `<LiveCable child-live-id="kid/${id}"></LiveCable>`
  async function nested() {
    const id = `p${++n}`, k = `k${n}`
    document.body.innerHTML = `<div live-id="${id}" live-component="par" live-actions="[]"></div>`
    DOM.mutate(document.body); await tick()
    const parent = subs.at(-1)
    parent.handlers.connected()
    const frame = (i) => ({ h: 'par', p: [`<div live-id="${id}" live-component="par" live-actions="[]">`, ph(k), '</div>'], c: { [`kid/${k}`]: { h: 'kid', p: [child(k, i)] } } })
    parent.handlers.received({ _refresh: frame('<button live-action="edit">Edit</button>'), _reply: false, _subscribed: true })
    await tick()
    const kid = subs.at(-1); kid.handlers.connected(); kid.handlers.received({ _status: 'subscribed', _subscribed: true })
    return { parent, kid, frame, k }
  }
  it("focuses what a child's own reply adds", async () => {
    const { kid, k } = await nested()
    document.querySelector('button').focus(); document.querySelector('button').click()
    kid.handlers.received({ _refresh: { h: 'kid', p: [child(k, '<input name="t" live-focus>')] }, _reply: true })
    expect(document.activeElement.tagName).toBe('INPUT')
  })
  it("focuses what a child's reply adds when it rides in its parent's refresh", async () => {
    const { parent, kid, frame } = await nested()
    document.querySelector('button').focus(); document.querySelector('button').click()
    expect(sent).toHaveLength(1)
    parent.handlers.received({ _refresh: frame('<input name="t" live-focus>'), _reply: false })
    kid.handlers.received({ _ack: true, _rendered: true })
    expect(document.querySelector('input')).not.toBeNull()
    expect(document.activeElement.tagName).toBe('INPUT')
  })
  it('moves no focus for a broadcast, and focuses the first of two for a reply', async () => {
    const c = await mount('<button live-action="edit">E</button>')
    c.render('<button live-action="edit">E</button><input id="a" live-focus>')
    expect(document.activeElement.id).not.toBe('a')
    c.$('button').click()
    c.render('<button live-action="edit">E</button><input id="a" live-focus><input id="b" live-focus><input id="d" live-focus>', { _reply: true })
    expect(document.activeElement.id).toBe('b')
  })
})

describe('live-focus while the user is typing', () => {
  const rows = (k) => Array.from({ length: k }, (_, i) => `<li id="r${i}"><button live-action="edit" live-focus>Edit</button></li>`).join('')
  const page = (k) => `<input name="q" live-reactive><ul>${rows(k)}</ul><p live-visible="load">More</p>`
  it('leaves focus alone in the reply to live-visible', async () => {
    const c = await mount(page(2)); c.$('input').focus()
    observers[0].frame(true); expect(params()).toEqual(['load?'])
    c.render(page(4), { _reply: true })
    expect(document.activeElement.tagName).toBe('INPUT')
  })
  it('leaves focus alone in the reply to a live-reactive write', async () => {
    const c = await mount(page(2)); c.$('input').focus(); c.$('input').value = 'a'
    c.$('input').dispatchEvent(new Event('input', { bubbles: true })); expect(sent).toHaveLength(1)
    c.render(page(4), { _reply: true })
    expect(document.activeElement.tagName).toBe('INPUT')
  })
  it('leaves focus where an action put it when a scroll is answered after it', async () => {
    const title = '<input id="title" live-focus>'
    const c = await mount(page(2)); c.$('#r0 button').focus(); c.$('#r0 button').click()
    observers[0].frame(true); expect(params()).toEqual(['edit?', 'load?'])
    c.render(title + page(2), { _reply: true }); expect(document.activeElement.id).toBe('title')
    c.render(title + page(4), { _reply: true }); expect(document.activeElement.id).toBe('title')
  })
  it('leaves focus alone when a click is answered before the typing after it', async () => {
    const c = await mount(`<button id="t" live-action="toggle">t</button>${page(0)}`)
    const type = (value) => { c.$('input').value = value; c.$('input').dispatchEvent(new Event('input', { bubbles: true })) }
    c.$('#t').click(); c.$('input').focus(); type('a')
    c.sub.handlers.received({ _ack: true }); type('ab')
    c.render(`<button id="t" live-action="toggle">t</button>${page(3)}`, { _reply: true })
    expect(document.activeElement.tagName).toBe('INPUT')
  })
})

describe('live-visible', () => {
  const list = (rows) => `<ul>${'<li>r</li>'.repeat(rows)}</ul><p live-visible="load">Loading more</p>`
  it('goes on while rows arrive and it stays in view, and stops when none do', async () => {
    const c = await mount(list(2)); const io = observers[0]
    io.frame(true); expect(sent).toHaveLength(1)
    c.render(list(4), { _reply: true }); await tick(); io.frame(true); expect(sent).toHaveLength(2)
    c.render(list(4), { _reply: true }); await tick(); io.frame(true); expect(sent).toHaveLength(2)
  })
  it('asks again when the socket dropped with its message in flight', async () => {
    const c = await mount(list(2)); const io = observers[0]
    io.frame(true); expect(sent).toHaveLength(1)
    c.sub.handlers.disconnected({ willAttemptReconnect: true }); await tick(); io.frame(true)
    c.render(list(2), { _subscribed: true }); c.sub.handlers.connected(); await tick(); io.frame(true)
    expect(sent).toHaveLength(2)
  })
  it('holds nothing while offline, so nothing is reported as not sent', async () => {
    const c = await mount(list(2)); const io = observers[0]
    const stalled = vi.fn(); c.root.addEventListener('live:stalled', stalled)
    vi.useFakeTimers()
    io.frame(true); c.sub.handlers.disconnected({ willAttemptReconnect: true })
    await vi.advanceTimersByTimeAsync(1); io.frame(true)
    await vi.advanceTimersByTimeAsync(31_000)
    expect(stalled).not.toHaveBeenCalled()
  })
  it('asks once a child the page already rendered is subscribed', async () => {
    document.body.innerHTML = `<div live-id="s${++n}" live-component="c" live-actions='${actions}'>${list(2)}</div>`
    DOM.mutate(document.body); await tick(); observers[0].frame(true)
    expect(sent).toHaveLength(0)
    const { handlers } = subs.at(-1)
    handlers.received({ _status: 'subscribed', _subscribed: true }); handlers.connected(); await tick(); observers[0].frame(true)
    expect(sent).toHaveLength(1)
  })
  it('asks again when a reconnect puts the list back to its first page', async () => {
    const c = await mount(list(2)); const io = observers[0]
    io.frame(true); c.render(list(4), { _reply: true }); await tick(); io.frame(true)
    c.render(list(6), { _reply: true }); await tick()
    io.frame(false) // pushed out, then the user scrolls to the end
    io.frame(true); c.render(list(6), { _reply: true }); await tick(); io.frame(true)
    const before = sent.length
    c.sub.handlers.disconnected({ willAttemptReconnect: true }); c.sub.handlers.connected()
    c.render(list(2), { _subscribed: true }); await tick(); io.frame(true)
    expect(sent.length).toBe(before + 1)
  })
  it('asks again when the rows come in a broadcast after an ack', async () => {
    const c = await mount(list(2)); const io = observers[0]
    io.frame(true); c.sub.handlers.received({ _ack: true }); await tick(); io.frame(true)
    c.render(list(4)); await tick(); io.frame(true)
    expect(sent).toHaveLength(2)
  })
  it('starts when the attribute arrives with the first render over the socket', async () => {
    const c = await mount('<p>Loading</p>')
    c.render('<p live-visible="load">Loading</p>'); await tick()
    observers[0].frame(true); expect(sent).toHaveLength(1)
  })
})

describe('forms', () => {
  it('sends a button outside the form tied to it with form=', async () => {
    const c = await mount('<form id="f" live-form="save"><input name="t" value="1"></form><button id="o" form="f" name="then" value="z">o</button>')
    c.$('#o').click()
    expect(params()).toEqual(['save?t=1&then=z'])
  })
  it('sends a debounced form whose button is no longer a submit button', async () => {
    const f = (type) => `<form live-form="save" live-debounce="100"><input name="t" value="1"><button type="${type}" name="b" value="2">x</button></form>`
    const c = await mount(f('submit')); vi.useFakeTimers()
    c.$('button').click(); c.render(f('button'))
    let error; try { vi.advanceTimersByTime(100) } catch (e) { error = String(e) }
    expect([error, params()]).toEqual([undefined, ['save?t=1']])
  })
})
