/**
 * Fires live:visible on a component's live-visible elements as they scroll
 * into view.
 *
 * An element that is still in view after a reply fires again only if the
 * component's size changed since it last fired. Without that, a page too
 * short to scroll would stop at its first batch, and an action with nothing
 * left to load would run forever.
 */
export default class VisibleElements {
  /** @type {HTMLElement} */
  #root
  /** @type {() => boolean} */
  #ready
  /** @type {IntersectionObserver|null} */
  #observer = null
  /** @type {Set<Element>} - Those in view */
  #shown = new Set()
  /** @type {WeakMap<Element, number>} - The component's size when each in view last fired */
  #fired = new WeakMap()

  /**
   * @param {HTMLElement} root - The component's root element
   * @param {Object} [options]
   * @param {() => boolean} [options.ready] - Whether a message would go out now.
   *   Call recheck() once it would.
   */
  constructor(root, { ready = () => true } = {}) {
    this.#root = root
    this.#ready = ready
  }

  /**
   * @param {Element} element
   */
  observe(element) {
    this.#observer ??= new IntersectionObserver((entries) => {
      entries.forEach(({ target, isIntersecting }) => isIntersecting ? this.#show(target) : this.#hide(target))
    })
    this.#observer.observe(element)
  }

  /**
   * @param {Element} element
   */
  unobserve(element) {
    this.#observer?.unobserve(element)
    this.#shown.delete(element)
  }

  /**
   * Look again at what is in view, as a reply may have moved it out.
   */
  recheck() {
    this.#shown.forEach((element) => {
      this.#observer.unobserve(element)
      this.#observer.observe(element)
    })
  }

  /**
   * Let what is in view fire again, as its last message got no reply.
   */
  forget() {
    this.#fired = new WeakMap()
  }

  #show(element) {
    this.#shown.add(element)

    // Its last message is still on the way; the reply brings a recheck
    if (!this.#ready() || element.hasAttribute('live-loading') || this.#fired.get(element) === this.#size) {
      return
    }

    this.#fired.set(element, this.#size)
    element.dispatchEvent(new CustomEvent('live:visible'))
  }

  #hide(element) {
    this.#shown.delete(element)
    this.#fired.delete(element)
  }

  get #size() {
    return this.#root.getElementsByTagName('*').length
  }
}
