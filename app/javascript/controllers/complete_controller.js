import { Controller } from "@hotwired/stimulus"

// Completes a field that names a term: as the reader types, lists the terms that match
// (by id or by label), so that an id does not have to be known by heart. Choosing one fills in its id.
export default class extends Controller {
  static values = { url: String, kinds: Array }

  connect() {
    this.list = document.createElement("datalist")
    this.list.id = `${this.element.id}-terms`
    this.element.after(this.list)
    this.element.setAttribute("list", this.list.id)
  }

  disconnect() { this.list.remove() }

  suggest() {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.load(), 150)
  }

  async load() {
    const text = this.element.value.trim()
    if (!text) return this.list.replaceChildren()
    const response = await fetch(`${this.urlValue}?q=${encodeURIComponent(text)}`)
    if (!response.ok) return
    const terms = (await response.json()).filter((term) => this.wanted(term))
    this.list.replaceChildren(...terms.map((term) => this.option(term)))
  }

  // Without kinds every term is offered; with them, the terms of those kinds (concept, class ...).
  wanted(term) {
    return this.kindsValue.length === 0 || term.kinds.some((kind) => this.kindsValue.includes(kind))
  }

  option(term) {
    const option = document.createElement("option")
    option.value = term.id
    option.label = term.label
    return option
  }
}
