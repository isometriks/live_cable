import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import { Application } from '@hotwired/stimulus'

const sent = []

vi.mock('@isometriks/live_cable/subscriptions', () => ({
  default: {
    subscribe: () => ({
      pendingCount: 0,
      confirmed: true,
      send: (message) => sent.push(message),
      discardPending: () => 0,
    }),
  },
}))

const { default: LiveController } = await import('../app/assets/javascript/controllers/live_controller.js')
const { default: DOM } = await import('../app/assets/javascript/dom.js')

describe('live controller', () => {
  let application

  beforeEach(async () => {
    sent.length = 0
    application = Application.start()
    application.register('live', LiveController)
  })

  afterEach(() => {
    application.stop()
    vi.useRealTimers()
  })

  async function mount(html, actions = '[]') {
    document.body.innerHTML = `
      <div data-controller="live" data-live-id-value="x" data-live-component-value="c" data-live-actions-value='${actions}'>
        ${html}
      </div>
    `
    await new Promise((resolve) => setTimeout(resolve, 0))
  }

  function change(element) {
    element.dispatchEvent(new Event('change', { bubbles: true }))
  }

  function lastReactive() {
    return sent.at(-1).messages.at(-1)
  }

  describe('reactive', () => {
    it('sends a checkbox as a boolean', async () => {
      await mount('<input type="checkbox" name="notify" data-action="change->live#reactive">')
      const checkbox = document.querySelector('input')

      checkbox.checked = true
      change(checkbox)
      expect(lastReactive()).toEqual({ _action: '_reactive', name: 'notify', value: true })

      checkbox.checked = false
      change(checkbox)
      expect(lastReactive()).toEqual({ _action: '_reactive', name: 'notify', value: false })
    })

    it('sends a checkbox as a boolean even with a value attribute', async () => {
      await mount('<input type="checkbox" name="agree" value="yes" data-action="change->live#reactive">')
      const checkbox = document.querySelector('input')

      checkbox.checked = false
      change(checkbox)

      expect(lastReactive().value).toBe(false)
    })

    it('sends every selected option of a multiple select', async () => {
      await mount(`
        <select multiple name="tags" data-action="change->live#reactive">
          <option value="a">A</option>
          <option value="b">B</option>
          <option value="c">C</option>
        </select>
      `)
      const select = document.querySelector('select')

      select.options[1].selected = true
      select.options[2].selected = true
      change(select)
      expect(lastReactive().value).toEqual(['b', 'c'])

      select.options[1].selected = false
      select.options[2].selected = false
      change(select)
      expect(lastReactive().value).toEqual([])
    })

    it('sends the value of a single select', async () => {
      await mount(`
        <select name="size" data-action="change->live#reactive">
          <option value="s">S</option>
          <option value="m">M</option>
        </select>
      `)
      const select = document.querySelector('select')

      select.value = 'm'
      change(select)

      expect(lastReactive().value).toBe('m')
    })

    it('sends the value of the chosen radio', async () => {
      await mount(`
        <input type="radio" name="size" value="s" data-action="change->live#reactive">
        <input type="radio" name="size" value="m" data-action="change->live#reactive">
      `)
      const radio = document.querySelector('input[value="m"]')

      radio.checked = true
      change(radio)

      expect(lastReactive()).toEqual({ _action: '_reactive', name: 'size', value: 'm' })
    })

    it('sends the value of a text input', async () => {
      await mount('<input type="text" name="query" data-action="input->live#reactive">')
      const input = document.querySelector('input')

      input.value = 'hello'
      input.dispatchEvent(new Event('input', { bubbles: true }))

      expect(lastReactive()).toEqual({ _action: '_reactive', name: 'query', value: 'hello' })
    })

    it('sends a debounced checkbox as a boolean', async () => {
      await mount(`
        <input type="checkbox" name="notify" data-action="change->live#reactive" data-live-debounce-param="1000">
        <input type="text" name="query" data-action="input->live#reactive">
      `)
      const checkbox = document.querySelector('input[type="checkbox"]')
      const input = document.querySelector('input[type="text"]')

      checkbox.checked = true
      change(checkbox)
      input.value = 'x'
      input.dispatchEvent(new Event('input', { bubbles: true }))

      expect(sent.at(-1).messages).toEqual([
        { _action: '_reactive', name: 'notify', value: true },
        { _action: '_reactive', name: 'query', value: 'x' },
      ])
    })
  })

  describe('debounced messages', () => {
    function input(element, value) {
      element.value = value
      element.dispatchEvent(new Event('input', { bubbles: true }))
    }

    const volume = `
      <input type="range" name="volume" data-action="input->live#reactive" data-live-debounce-param="300">
      <input type="number" name="volume" data-action="input->live#reactive" data-live-debounce-param="300">
    `

    it('sends pending updates ahead of an action in the order they were made', async () => {
      await mount(`${volume}<button data-action="live#action_$save">Save</button>`, '["save"]')
      vi.useFakeTimers()
      const [range, number] = document.querySelectorAll('input')

      input(range, '50')
      input(number, '70')
      document.querySelector('button').click()

      expect(sent.at(-1).messages).toEqual([
        { _action: '_reactive', name: 'volume', value: '50' },
        { _action: '_reactive', name: 'volume', value: '70' },
        { _action: 'save', params: '' },
      ])
    })

    it('marks a field whose pending update an action sends as waiting on its reply', async () => {
      await mount(`${volume}<button data-action="live#action_$save">Save</button>`, '["save"]')
      vi.useFakeTimers()
      const [range, number] = document.querySelectorAll('input')

      input(range, '50')
      document.querySelector('button').click()

      expect(range.hasAttribute('live-loading')).toBe(true)
      expect(number.hasAttribute('live-loading')).toBe(false)
    })

    it('keeps a firing update in its place among the pending ones', async () => {
      await mount(volume)
      vi.useFakeTimers()
      const [range, number] = document.querySelectorAll('input')

      input(range, '50')
      vi.advanceTimersByTime(100)
      input(number, '70')
      vi.advanceTimersByTime(200)

      expect(sent).toHaveLength(1)
      expect(sent[0].messages).toEqual([
        { _action: '_reactive', name: 'volume', value: '50' },
        { _action: '_reactive', name: 'volume', value: '70' },
      ])
    })
  })

  describe('form', () => {
    const form = (attributes = '') => `
      <form data-action="live#form_$save:prevent" data-live-item-id-param="5" ${attributes}>
        <input name="title" value="x">
      </form>
    `

    function lastCall() {
      return sent.at(-1).messages.at(-1)
    }

    function addFileField(formEl) {
      const input = document.createElement('input')
      input.type = 'file'
      input.name = 'photo'
      formEl.append(input)
      return input
    }

    it('sends its live-value params with its fields', async () => {
      await mount(form(), '["save"]')

      document.querySelector('form').requestSubmit()

      expect(lastCall()).toEqual({ _action: 'save', params: 'title=x&item_id=5' })
    })

    it('sends the name and value of the button that submitted it', async () => {
      await mount(form(), '["save"]')
      const formEl = document.querySelector('form')
      formEl.insertAdjacentHTML('beforeend', `
        <button name="then" value="close">Save</button>
        <button name="then" value="another">Save and add another</button>
      `)

      formEl.lastElementChild.click()
      expect(lastCall().params).toBe('title=x&then=another&item_id=5')

      formEl.requestSubmit()
      expect(lastCall().params).toBe('title=x&item_id=5')
    })

    it('sends a debounced form whose button has gone', async () => {
      await mount(form('data-live-debounce-param="100"'), '["save"]')
      const formEl = document.querySelector('form')
      formEl.insertAdjacentHTML('beforeend', '<button name="then" value="close">Save</button>')
      vi.useFakeTimers()

      formEl.lastElementChild.click()
      formEl.lastElementChild.remove()
      vi.advanceTimersByTime(100)

      expect(lastCall().params).toBe('title=x&item_id=5')
    })

    it('leaves a chosen file out and says so', async () => {
      await mount(form(), '["save"]')
      const formEl = document.querySelector('form')
      const errors = vi.spyOn(console, 'error').mockImplementation(() => {})
      addFileField(formEl).files = [new File(['x'], 'cat.png')]

      formEl.requestSubmit()

      expect(lastCall().params).toBe('title=x&item_id=5')
      expect(errors).toHaveBeenCalledWith(expect.stringContaining('The file in "photo" wasn\'t sent'))
      errors.mockRestore()
    })

    it('leaves an empty file field out quietly', async () => {
      await mount(form(), '["save"]')
      const formEl = document.querySelector('form')
      const errors = vi.spyOn(console, 'error').mockImplementation(() => {})
      addFileField(formEl)

      formEl.requestSubmit()

      expect(lastCall().params).toBe('title=x&item_id=5')
      expect(errors).not.toHaveBeenCalled()
      errors.mockRestore()
    })

    it('sends its live-value params with its fields after a debounce, or when another message flushes it', async () => {
      await mount(`${form('data-live-debounce-param="100"')}<button data-action="live#action_$save">Go</button>`, '["save"]')
      vi.useFakeTimers()

      try {
        document.querySelector('form').requestSubmit()
        vi.advanceTimersByTime(100)

        expect(lastCall()).toEqual({ _action: 'save', params: 'title=x&item_id=5' })

        document.querySelector('form').requestSubmit()
        document.querySelector('button').click()

        expect(sent.at(-1).messages[0]).toEqual({ _action: 'save', params: 'title=x&item_id=5' })
      } finally {
        vi.useRealTimers()
      }
    })
  })

  describe('actions', () => {
    it('calls an action added to the actions value after connecting', async () => {
      const error = vi.spyOn(console, 'error').mockImplementation(() => {})
      await mount('<button data-action="click->live#action_$increment">inc</button>', '["increment"]')
      const root = document.querySelector('[data-controller="live"]')

      root.setAttribute('data-live-actions-value', JSON.stringify(['increment', 'double']))
      root.insertAdjacentHTML('beforeend', '<button id="double" data-action="click->live#action_$double">double</button>')
      await new Promise((resolve) => setTimeout(resolve, 0))
      document.getElementById('double').click()
      error.mockRestore()

      expect(sent.at(-1)?.messages).toEqual([{ _action: 'double', params: '' }])
    })
  })

  describe('live-confirm', () => {
    const button = '<button data-action="live#action_$remove" live-confirm="Delete it?">x</button>'
    const ask = LiveController.confirm

    afterEach(() => {
      LiveController.confirm = ask
    })

    it('sends the action only once the user agrees', async () => {
      LiveController.confirm = vi.fn(() => false)
      await mount(button, '["remove"]')

      document.querySelector('button').click()
      expect(sent).toHaveLength(0)
      expect(LiveController.confirm).toHaveBeenCalledWith('Delete it?', document.querySelector('button'))

      LiveController.confirm = () => true
      document.querySelector('button').click()
      expect(sent).toHaveLength(1)
    })

    it('waits for a dialog that answers later', async () => {
      let answer
      LiveController.confirm = () => new Promise((resolve) => { answer = resolve })
      await mount(button, '["remove"]')

      document.querySelector('button').click()
      expect(sent).toHaveLength(0)

      answer(true)
      await Promise.resolve()
      expect(sent).toHaveLength(1)
    })

    it('asks nothing when it is blank', async () => {
      LiveController.confirm = vi.fn()
      await mount(button.replace('Delete it?', ''), '["remove"]')

      document.querySelector('button').click()

      expect(LiveController.confirm).not.toHaveBeenCalled()
      expect(sent).toHaveLength(1)
    })

    it("asks a submit button's question rather than its form's", async () => {
      LiveController.confirm = vi.fn(() => false)
      await mount(`
        <form data-action="live#form_$save:prevent" live-confirm="Save?">
          <button live-confirm="Publish?">Publish</button>
        </form>
      `, '["save"]')

      document.querySelector('button').click()

      expect(LiveController.confirm).toHaveBeenCalledOnce()
      expect(LiveController.confirm).toHaveBeenCalledWith('Publish?', document.querySelector('button'))
      expect(sent).toHaveLength(0)
    })
  })

  describe('live-visible', () => {
    let observers

    class FakeIntersectionObserver {
      constructor(callback) {
        this.callback = callback
        this.observed = new Set()
        observers.push(this)
      }

      observe(element) { this.observed.add(element) }
      unobserve(element) { this.observed.delete(element) }
      report(isIntersecting) {
        this.callback(Array.from(this.observed, (target) => ({ target, isIntersecting })))
      }
    }

    beforeEach(() => {
      observers = []
      vi.stubGlobal('IntersectionObserver', FakeIntersectionObserver)
    })

    afterEach(() => vi.unstubAllGlobals())

    async function mountList() {
      await mount(`
        <ul><li>1</li></ul>
        <p data-live-target="visible" data-action="live:visible->live#action_$load" data-live-page-param='"2"'></p>
      `, '["load"]')
      const root = document.querySelector('[data-controller=live]')
      return {
        observer: observers.at(-1),
        controller: application.getControllerForElementAndIdentifier(root, 'live'),
        addRow: () => root.querySelector('ul').insertAdjacentHTML('beforeend', '<li>2</li>'),
      }
    }

    it('calls the action as the element comes into view, with its params', async () => {
      const { observer } = await mountList()

      observer.report(false)
      expect(sent).toHaveLength(0)

      observer.report(true)
      expect(sent.at(-1).messages).toEqual([{ _action: 'load', params: 'page=2' }])
    })

    it('calls it again when the reply added rows and left it in view', async () => {
      const { observer, controller, addRow } = await mountList()
      observer.report(true)

      controller.finishLoading()
      addRow()
      observer.report(true)

      expect(sent).toHaveLength(2)
    })

    it('stops when the reply added nothing, until it comes back into view', async () => {
      const { observer, controller } = await mountList()
      observer.report(true)

      controller.finishLoading()
      observer.report(true)
      expect(sent).toHaveLength(1)

      observer.report(false)
      observer.report(true)
      expect(sent).toHaveLength(2)
    })

    it('waits for the reply before calling it again', async () => {
      const { observer, addRow } = await mountList()
      observer.report(true)
      addRow()

      observer.report(false)
      observer.report(true)

      expect(sent).toHaveLength(1)
    })
  })

  describe('action', () => {
    it('sends live-value params as they are written', async () => {
      await mount(`
        <button live-action="pick"
                live-value-id="12345678901234567890"
                live-value-price="1.50"
                live-value-code="1e3"
                live-value-ids="[1,2]"
                live-value-filter='{"a":1}'
                live-value-padded=" 5 "
                live-value-item-id="7">Pick</button>
      `, '["pick"]')
      DOM.mutate(document.body)
      await new Promise((resolve) => setTimeout(resolve, 0))

      document.querySelector('button').click()

      expect(Object.fromEntries(new URLSearchParams(sent.at(-1).messages.at(-1).params))).toEqual({
        id: '12345678901234567890',
        price: '1.50',
        code: '1e3',
        ids: '[1,2]',
        filter: '{"a":1}',
        padded: ' 5 ',
        item_id: '7',
      })
    })
  })
})
