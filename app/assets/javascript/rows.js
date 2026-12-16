/**
 * Row ops applied straight to the page.
 *
 * A refresh whose only changes are row ops on keyed loops (see tree.js) can
 * be applied to the elements those rows rendered instead of rebuilding the
 * component's HTML and morphing all of it. Each row of a keyed loop renders
 * one element, keyed by its live-key or id, or, in a loop whose body is only
 * a live(...) call, by the live id of the child component whose root it is,
 * so the loop's rows are a run of sibling elements: new rows are inserted
 * into it, gone rows removed, moved rows moved, and changed rows morphed one
 * by one.
 *
 * A collection stream's rows are the element children of its live-stream
 * container, so a stream is found by its container and can take rows while
 * it is empty.
 *
 * Anything this can't place exactly - an empty loop with nothing to insert
 * next to, rows the page no longer shows as the client holds them, a loop
 * inside a live-ignore or live-loading element, a row that doesn't render
 * one element keyed as the client holds it - makes patchRows return false
 * before it changes anything, and the caller morphs as usual.
 */

import {
  applyPart, keyChanges, renderNode, Op, KEY_ID, KEYS, OPS, ROWS, SCOPE, STREAM, VALUES,
} from "@isometriks/live_cable/tree"

const INSERTS = new Set([Op.APPEND, Op.PREPEND, Op.INSERT])

/**
 * The keyed loops a refresh changes, when row ops are all it carries. A part
 * that re-ran to the HTML already held changes nothing.
 *
 * @param {Array} stored - The parts held for the template
 * @param {Array} parts - The refresh's parts
 * @param {Object.<string, string[]>} statics - The statics held for the template
 * @returns {Array<{path: number[], before: Object, ops: Array, around: string[]}>|null}
 */
export function rowOpLoops(stored, parts, statics) {
  const loops = []

  for (let index = 0; index < parts.length; index++) {
    const part = parts[index]
    const around = [stored[index - 1], stored[index + 1]].map(text => typeof text === 'string' ? text : '')

    if (part !== null && part !== stored[index] && !collect(stored[index], part, [index], loops, statics, around)) {
      return null
    }
  }

  return loops.length > 0 ? loops : null
}

/**
 * The collection streams a refresh leaves in place: those whose node it
 * neither replaces nor sits inside a part or branch it replaces, with the
 * row ops it carries for each, if any. With no parts, every stream held.
 *
 * @param {Array} stored - The parts held for the template
 * @param {Array|null} parts - The refresh's parts
 * @param {Object.<string, string[]>} statics - The statics held for the template
 * @returns {Array<{path: number[], before: Object, ops: Array|null, around: string[]}>}
 */
export function heldStreams(stored, parts, statics) {
  const streams = []

  const walk = (node, update, path, around) => {
    if (!isNode(node) || node[SCOPE] === null || node[SCOPE] === undefined ||
        (update != null && (!isNode(update) || SCOPE in update))) {
      return
    }

    if (Array.isArray(node[ROWS])) {
      const opsOnly = update == null || (Array.isArray(update[OPS]) && Object.keys(update).length === 1)

      if (node[STREAM] !== undefined && node[KEYS] && opsOnly) {
        streams.push({ path, before: node, ops: update?.[OPS] ?? null, around })
      }

      return
    }

    const template = statics[node[SCOPE]] ?? []

    node[VALUES].forEach((value, index) =>
      walk(value, update?.[VALUES]?.[index], [...path, index], [template[index] ?? '', template[index + 1] ?? '']))
  }

  stored.forEach((part, index) => {
    const around = [stored[index - 1], stored[index + 1]].map(text => typeof text === 'string' ? text : '')
    walk(part, parts?.[index], [index], around)
  })

  return streams
}

/**
 * A stream's container when it shows exactly the rows held for it and
 * nothing keeps a morph out of it.
 *
 * @param {Element} root - The component's element
 * @param {Object} node - The stream's node
 * @returns {Element|null}
 */
export function heldContainer(root, node) {
  const container = streamContainer(root, node[STREAM])

  return container && !blocked(root, container) && container.childElementCount === node[KEYS].length ? container : null
}

/**
 * @param {Array} parts
 * @param {number[]} path - A part index, then value indices
 * @returns {Object} The node at the path
 */
export function nodeAt(parts, [index, ...rest]) {
  return rest.reduce((node, value) => node[VALUES][value], parts[index])
}

/**
 * `around` is the markup either side of the node, which for a stream ends
 * and starts with the whitespace its container holds around the rows.
 */
function collect(node, update, path, loops, statics, around) {
  if (!isNode(node) || !isNode(update) || SCOPE in update) {
    return false
  }

  if (Array.isArray(node[ROWS])) {
    if (!node[KEYS] || !Array.isArray(update[OPS]) || Object.keys(update).length !== 1) {
      return false
    }

    loops.push({ path, before: node, ops: update[OPS], around })
    return true
  }

  const template = statics[node[SCOPE]] ?? []

  return Object.entries(update[VALUES] ?? {}).every(([index, change]) =>
    collect(node[VALUES][Number(index)], change, [...path, Number(index)], loops, statics,
      [template[Number(index)] ?? '', template[Number(index) + 1] ?? '']))
}

function isNode(value) {
  return value !== null && typeof value === 'object'
}

/**
 * The HTML of the rows applying the loops' ops builds: those inserted or
 * updated.
 *
 * @param {Array<{before: Object, ops: Array}>} loops
 * @param {Object.<string, string[]>} statics
 * @returns {string[]}
 */
export function builtRows(loops, statics) {
  const html = []

  for (const { before, ops } of loops) {
    const after = applyPart(before, { [OPS]: ops })
    const rows = new Map(after[KEYS].map((key, index) => [key, after[ROWS][index]]))

    for (const key of new Set(ops.filter(([code]) => INSERTS.has(code) || code === Op.UPDATE).map(([, key]) => key))) {
      if (rows.has(key)) {
        const oneRow = { [SCOPE]: before[SCOPE], [KEY_ID]: before[KEY_ID], [KEYS]: [key], [ROWS]: [rows.get(key)] }
        html.push(renderNode(oneRow, statics))
      }
    }
  }

  return html
}

/**
 * Apply each loop's row ops to the page.
 *
 * A row one loop removes and another inserts, such as a card moved to
 * another column, keeps its element: it is moved into the other loop's rows,
 * and morphed into its new row unless it is a child component with no render
 * in this refresh.
 *
 * @param {Element} root - The component's element
 * @param {Array<{before: Object, after: Object, ops: Array, around: string[]}>} loops
 * @param {Object.<string, string[]>} statics
 * @param {Object} hooks
 * @param {function(string, string): Node} hooks.buildRow - Builds a row's element from its HTML, in the namespace of the rows it joins
 * @param {function(Element, Element): Element} hooks.morphRow - Morphs a row into a built one
 * @param {function(string): boolean} [hooks.rendered] - Whether the refresh carries a render for the child component with this live id
 * @returns {boolean} Whether the rows were patched; false means nothing changed
 */
export function patchRows(root, loops, statics, { buildRow, morphRow, rendered = () => true }) {
  const located = []
  const streams = []

  for (const loop of loops) {
    if (loop.before[STREAM] !== undefined) {
      const plan = planStream(root, loop, statics, buildRow)

      if (!plan) {
        return false
      }

      streams.push(plan)
      continue
    }

    const template = statics[loop.before[SCOPE]]
    const byChild = template && rowsAreChildren(template)
    const elements = template && locateRun(root, loop.before[KEYS], byChild)

    if (!elements) {
      return false
    }

    located.push({ loop, template, byChild, elements, departing: new Map() })
  }

  const leaving = leavingRows(located)
  const plans = []

  for (const loop of located) {
    const plan = planLoop(loop, statics, buildRow, leaving, rendered)

    if (!plan) {
      return false
    }

    plans.push(plan)
  }

  const runs = plans.map(({ elements, lead, trail }) => new Run(elements.values(), lead, trail))

  // Every loop places its rows, a stand-in holding the place of each row
  // another loop hands over, before any loop takes its rows out
  plans.forEach((plan, index) => placeRows(plan, runs[index], morphRow))
  plans.forEach((plan, index) => dropRows(plan, runs[index]))

  for (const plan of plans) {
    for (const [key, { element }] of plan.arriving) {
      if (plan.built.has(key)) {
        morphRow(element, plan.built.get(key))
      }
    }
  }

  streams.forEach(plan => applyStreamPlan(plan, morphRow))

  return true
}

/**
 * The rows the loops remove, by key, each with the map of its loop's rows
 * that another loop takes.
 */
function leavingRows(located) {
  const leaving = new Map()

  for (const { loop, elements, departing } of located) {
    const kept = new Set(loop.after[KEYS])

    for (const [key, element] of elements) {
      if (!kept.has(key)) {
        leaving.set(key, { element, departing, standIn: null, run: null })
      }
    }
  }

  return leaving
}

function planLoop({ loop: { before, after, ops }, template, byChild, elements, departing }, statics, buildRow, leaving, rendered) {
  const rows = new Map(after[KEYS].map((key, index) => [key, after[ROWS][index]]))
  const changed = new Set()
  const placed = new Set()

  for (const [code, key, ...args] of ops) {
    if (INSERTS.has(code) || code === Op.UPDATE) {
      changed.add(key)
    }

    if (INSERTS.has(code) || code === Op.MOVE) {
      placed.add(key)
    } else if (code === Op.SORT) {
      [key, ...args].forEach(sorted => placed.add(sorted))
    }
  }

  const namespace = elements.values().next().value.namespaceURI
  const built = new Map()
  const arriving = new Map()

  for (const key of changed) {
    if (!rows.has(key)) {
      continue
    }

    const left = elements.has(key) ? null : leaving.get(key)
    const moves = left && left.element.namespaceURI === namespace && rowKey(left.element, byChild) === key
    let element = null

    if (!moves || !byChild || rendered(key)) {
      element = buildRow(renderNode({ [SCOPE]: before[SCOPE], [ROWS]: [rows.get(key)] }, statics).trim(), namespace)

      if (!(element instanceof Element) || element.namespaceURI !== namespace || rowKey(element, byChild) !== key) {
        return null
      }

      built.set(key, element)
    }

    // A morph into a row of another tag would replace the element
    if (moves && (!element || element.nodeName === left.element.nodeName)) {
      leaving.delete(key)
      left.departing.set(key, left)
      arriving.set(key, left)
    }
  }

  return {
    elements,
    arriving,
    departing,
    built,
    placed,
    keys: after[KEYS],
    lead: template[0].match(/^\s*/)[0],
    trail: template[template.length - 1].match(/\s*$/)[0],
  }
}

/**
 * Whether a loop's rows are child components: its body is only a live(...)
 * call, so its statics are the whitespace around it.
 */
function rowsAreChildren(template) {
  return template.length === 2 && template.every(text => text.trim() === '')
}

/**
 * The elements of a loop's rows, by key, when the page shows exactly those
 * rows in that order as one run of siblings inside the component.
 */
function locateRun(root, keys, byChild) {
  if (keys.length === 0) {
    return null
  }

  let element = findRow(root, keys[0], byChild)

  if (!element || blocked(root, element.parentElement)) {
    return null
  }

  const elements = new Map()

  for (const key of keys) {
    if (!element || rowKey(element, byChild) !== key) {
      return null
    }

    elements.set(key, element)
    element = element.nextElementSibling
  }

  return elements
}

/**
 * Only a row that is inserted again can move in a stream, so only the rows
 * the ops touch are looked up, and each new or inserted row goes in after
 * the one before it, which puts every row in place. Row markup has no
 * whitespace around its element; while the container is empty it holds
 * only the whitespace the template puts around the rows.
 */
function planStream(root, { before, after, ops, around: [opening, closing] }, statics, buildRow) {
  const container = streamContainer(root, before[STREAM])
  const template = statics[before[SCOPE]]
  const lead = opening.match(/\s*$/)[0]

  if (!container || !template || blocked(root, container) || container.childElementCount !== before[KEYS].length ||
      /^\s/.test(template[0]) || /\s$/.test(template[template.length - 1]) ||
      (before[KEYS].length === 0 && container.textContent !== lead + closing.match(/^\s*/)[0])) {
    return null
  }

  const find = rowFinder(container)
  const inserted = new Set(ops.filter(([code]) => INSERTS.has(code)).map(([, key]) => key))
  const changed = new Set([...inserted, ...ops.filter(([code]) => code === Op.UPDATE).map(([, key]) => key)])
  const { gone, held, touched } = streamChanges(before, after, changed)
  const removed = gone.map(find)
  const morphs = []
  const placements = []
  const anchors = new Map()

  for (const index of touched) {
    const key = after[KEYS][index]
    const oneRow = { [SCOPE]: before[SCOPE], [KEY_ID]: before[KEY_ID], [KEYS]: [key], [ROWS]: [after[ROWS][index]] }
    const element = buildRow(renderNode(oneRow, statics), container.namespaceURI)

    if (!(element instanceof Element) || rowKey(element) !== key) {
      return null
    }

    if (held(key)) {
      morphs.push({ key, existing: find(key), element })
    }

    if (!held(key) || inserted.has(key)) {
      const previous = index > 0 ? after[KEYS][index - 1] : null

      if (previous !== null && held(previous)) {
        anchors.set(previous, find(previous))
      }

      placements.push({ key, element: held(key) ? null : element, previous })
    }
  }

  if (removed.includes(null) || morphs.some(({ existing }) => !existing) || [...anchors.values()].includes(null)) {
    return null
  }

  return { stream: true, start: { container, offset: lead.length }, removed, morphs, placements, anchors }
}

/**
 * The keys held before that the ops removed, whether a key was held before,
 * and in order the indices in `after` of the rows to build: those new or
 * changed. From what applying the ops recorded when there is a record,
 * without going through every row.
 */
function streamChanges(before, after, changed) {
  const record = keyChanges(before, after)

  if (!record) {
    const held = new Set(before[KEYS])
    const kept = new Set(after[KEYS])
    const touched = []

    after[KEYS].forEach((key, index) => {
      if (!held.has(key) || changed.has(key)) {
        touched.push(index)
      }
    })

    return { gone: before[KEYS].filter(key => !kept.has(key)), held: key => held.has(key), touched }
  }

  const { added, removed, keys } = record
  const named = [...new Set([...added, ...changed])].filter(key => keys.has(key))
  const positions = named.length > 32 ? new Map(after[KEYS].map((key, index) => [key, index])) : null
  const touched = named.map(key => positions ? positions.get(key) : after[KEYS].indexOf(key)).sort((a, b) => a - b)

  return { gone: [...removed], held: key => !added.has(key), touched }
}

/**
 * Finds a row of the container by its key without a selector, so any id
 * works, and ignores an element elsewhere with the same id.
 */
function rowFinder(container) {
  let byKey = null

  return (key) => {
    const element = container.ownerDocument.getElementById(key)

    if (element?.parentElement === container && rowKey(element) === key) {
      return element
    }

    byKey ??= new Map(Array.from(container.children, child => [rowKey(child), child]))

    return byKey.get(key) ?? null
  }
}

/**
 * A held row an insert names again is moved, with moveBefore where the
 * browser allows it, as a keyed loop's moved rows are.
 */
function applyStreamPlan({ start, removed, morphs, placements, anchors }, morphRow) {
  const placed = new Map(anchors)

  for (const { key, existing, element } of morphs) {
    placed.set(key, morphRow(existing, element))
  }

  removed.forEach(element => element.remove())

  for (const { key, element: built, previous } of placements) {
    const element = built ?? placed.get(key)
    const anchor = previous === null ? null : placed.get(previous)
    const first = start.container.firstElementChild
    const put = built ? (parent, node, child) => parent.insertBefore(node, child) : moveBefore

    if (anchor ? anchor.nextElementSibling !== element : first !== element) {
      if (anchor) {
        put(anchor.parentNode, element, anchor.nextSibling)
      } else if (first) {
        put(first.parentNode, element, first)
      } else {
        insertAt(start, element)
      }
    }

    placed.set(key, element)
  }
}

const containers = new WeakMap()

/**
 * The component's own live-stream element for a stream: a nested
 * component's stream of the same name is never it.
 */
function streamContainer(root, name) {
  const cached = containers.get(root)?.get(name)

  if (cached && ownsStream(root, cached, name)) {
    return cached
  }

  const candidates = [root, ...root.querySelectorAll('[live-stream]')].filter(element => ownsStream(root, element, name))

  if (candidates.length !== 1) {
    return null
  }

  if (!containers.has(root)) {
    containers.set(root, new Map())
  }

  containers.get(root).set(name, candidates[0])

  return candidates[0]
}

function ownsStream(root, element, name) {
  return element.getAttribute('live-stream') === name && root.contains(element) &&
    element.closest('[data-live-id-value]') === root
}

/**
 * The one element of the component keyed `key`. When another element, such
 * as a second loop's row or a field inside a row, has the key too, the run
 * can't be told apart, so there is none.
 */
function findRow(root, key, byChild) {
  const found = Array.from(root.querySelectorAll(byChild ? '[data-live-id-value]' : '[live-key], [id]')).filter(element =>
    rowKey(element, byChild) === key && element.parentElement.closest('[data-live-id-value]') === root)

  return found.length === 1 ? found[0] : null
}

function blocked(root, element) {
  for (let node = element; node && node !== root; node = node.parentElement) {
    if (node.hasAttribute('live-ignore') || node.hasAttribute('live-loading')) {
      return true
    }
  }

  return root.hasAttribute('live-ignore')
}

/**
 * The key a row element was rendered with: its first live-key or id
 * attribute, as the server reads it, or the live id of the child component
 * it is the root of.
 */
function rowKey(element, byChild) {
  if (byChild) {
    const id = element.getAttribute('data-live-id-value')
    const component = element.getAttribute('data-live-component-value')

    return id === null || component === null ? null : `${component}/${id}`
  }

  const liveKey = element.getAttribute('live-key')
  const id = element.getAttribute('id')

  if (liveKey === null || id === null) {
    return liveKey ?? id
  }

  return Array.from(element.attributes).find(({ name }) => name === 'live-key' || name === 'id').value
}

/**
 * Morph a loop's changed rows and put its rows in their new order, a
 * stand-in in the place of each row another loop hands over.
 */
function placeRows({ elements, arriving, built, placed, keys }, run, morphRow) {
  const current = new Map(elements)

  for (const [key, element] of built) {
    const existing = current.get(key)

    if (existing) {
      const morphed = morphRow(existing, element)

      if (morphed !== existing) {
        run.replace(existing, morphed)
        current.set(key, morphed)
      }
    } else if (!arriving.has(key)) {
      current.set(key, element)
    }
  }

  for (const [key, handover] of arriving) {
    handover.standIn = document.createElement('template')
    handover.run = run
    current.set(key, handover.standIn)
  }

  // Rows no op placed keep their order, so placing the others after the row
  // before them in the new order puts every row in place
  let previous = null

  for (const key of keys) {
    const element = current.get(key)

    if (placed.has(key) || !run.has(element)) {
      run.place(element, previous)
    }

    previous = element
  }
}

/**
 * Take out the rows a loop no longer has, moving each row another loop
 * takes into the place its stand-in holds.
 */
function dropRows({ elements, departing, keys }, run) {
  const kept = new Set(keys)

  for (const [key, element] of elements) {
    const handover = departing.get(key)

    if (handover) {
      run.release(element)
      handover.run.replace(handover.standIn, element)
      moveBefore(handover.standIn.parentNode, element, handover.standIn)
      handover.standIn.remove()
    } else if (!kept.has(key)) {
      run.remove(element)
    }
  }
}

/**
 * The sibling elements of one loop's rows, and the whitespace the row
 * markup puts around each: `lead` before a row's element and `trail` after
 * it, so two rows are separated by trail + lead.
 */
class Run {
  #members
  #head
  #lead
  #trail

  constructor(elements, lead, trail) {
    this.#members = new Set(elements)
    this.#head = this.#members.values().next().value
    this.#lead = lead
    this.#trail = trail
  }

  has(element) {
    return this.#members.has(element)
  }

  replace(existing, element) {
    this.#members.delete(existing)
    this.#members.add(element)

    if (this.#head === existing) {
      this.#head = element
    }
  }

  /**
   * Put a row right after `previous`, or first when it is null. A row
   * already in the run is moved rather than taken out and put back, where
   * the browser can, so an iframe in it stays loaded and focus, a text
   * selection and running transitions in it are kept.
   */
  place(element, previous) {
    const moving = this.#members.has(element)

    if (moving) {
      if (previous ? this.#nextMember(previous) === element : this.#head === element) {
        return
      }

      this.#unlink(element)
    }

    const separator = this.#text(this.#trail + this.#lead)
    const put = moving ? moveBefore : (parent, node, child) => parent.insertBefore(node, child)

    if (previous) {
      put(previous.parentNode, element, previous.nextSibling)
      if (separator) {
        previous.parentNode.insertBefore(separator, element)
      }
    } else {
      const head = this.#head
      put(head.parentNode, element, head)
      if (separator) {
        head.parentNode.insertBefore(separator, head)
      }
      this.#head = element
    }

    this.#members.add(element)
  }

  remove(element) {
    this.#unlink(element)
    element.remove()
  }

  /**
   * Take a row out of the run, leaving it on the page for another run to
   * move into its own.
   */
  release(element) {
    this.#unlink(element)
  }

  /**
   * Take a row out of the run, and the whitespace that separates it, but
   * not off the page.
   */
  #unlink(element) {
    const separator = this.#trail + this.#lead
    const next = this.#nextMember(element)

    if (this.#head !== element) {
      trimEnd(element.previousSibling, separator)
    } else if (next) {
      trimStart(element.nextSibling, separator)
    } else {
      trimEnd(element.previousSibling, this.#lead)
      trimStart(element.nextSibling, this.#trail)
    }

    if (this.#head === element) {
      this.#head = next
    }

    this.#members.delete(element)
  }

  #nextMember(element) {
    const next = element.nextElementSibling

    return next && this.#members.has(next) ? next : null
  }

  #text(text) {
    return text === '' ? null : document.createTextNode(text)
  }
}

/**
 * Move a node before `child` with moveBefore when the browser has it and
 * allows the move (both ends on the page, in one document).
 */
function moveBefore(parent, node, child) {
  if (typeof parent.moveBefore === 'function') {
    try {
      parent.moveBefore(node, child)
      return
    } catch {
      // Falls back to a plain insert, which reloads iframes and drops focus
    }
  }

  parent.insertBefore(node, child)
}

/**
 * Insert nodes at an offset into the text of a container that holds no
 * elements.
 */
function insertAt({ container, offset }, ...nodes) {
  let rest = offset

  for (const text of Array.from(container.childNodes).filter(node => node.nodeType === Node.TEXT_NODE)) {
    if (rest < text.data.length) {
      (rest === 0 ? text : text.splitText(rest)).before(...nodes)
      return
    }

    rest -= text.data.length

    if (rest === 0) {
      text.after(...nodes)
      return
    }
  }

  container.append(...nodes)
}

function trimEnd(node, text) {
  trim(node, text, 'previousSibling')
}

function trimStart(node, text) {
  trim(node, text, 'nextSibling')
}

/**
 * Take `text` off the text that runs from `node` in a direction, which
 * earlier patches may have left in more than one text node.
 */
function trim(node, text, direction) {
  const backwards = direction === 'previousSibling'
  const nodes = []

  for (let current = node; current?.nodeType === Node.TEXT_NODE; current = current[direction]) {
    nodes.push(current)
  }

  const joined = (backwards ? nodes.slice().reverse() : nodes).map(textNode => textNode.data).join('')

  if (!text || !(backwards ? joined.endsWith(text) : joined.startsWith(text))) {
    return
  }

  let rest = text.length

  for (const textNode of nodes) {
    const taken = Math.min(rest, textNode.data.length)
    textNode.data = backwards ? textNode.data.slice(0, textNode.data.length - taken) : textNode.data.slice(taken)
    rest -= taken
  }
}
