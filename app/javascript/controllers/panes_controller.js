import { Controller } from "@hotwired/stimulus"

// Drag the edge of the tree or of the assistant to resize it; a double click puts it back.
// Widths are kept in this browser, on <html> so they survive page changes.
export default class extends Controller {
  connect() {
    for (const side of ["sidebar", "chat"]) {
      const width = localStorage.getItem(this.key(side))
      if (width) this.set(side, width)
    }
  }

  grab(event) {
    const side = event.params.side
    const width = event.currentTarget.parentElement.getBoundingClientRect().width
    // The tree grows to the right, the assistant to the left.
    // The page in the middle keeps at least 420px.
    const room = width + this.element.querySelector(".main").getBoundingClientRect().width - 420
    this.dragging = { side, from: event.clientX, width, room, direction: side === "sidebar" ? 1 : -1 }
    event.currentTarget.setPointerCapture(event.pointerId)
    event.preventDefault()
  }

  move(event) {
    if (!this.dragging) return
    const { side, from, width, room, direction } = this.dragging
    const wanted = width + direction * (event.clientX - from)
    this.dragging.now = Math.round(Math.max(Math.min(wanted, room), 200))
    this.set(side, this.dragging.now)
  }

  release() {
    if (this.dragging?.now) localStorage.setItem(this.key(this.dragging.side), this.dragging.now)
    this.dragging = null
  }

  reset(event) {
    localStorage.removeItem(this.key(event.params.side))
    document.documentElement.style.removeProperty(`--${event.params.side}-width`)
  }

  key(side) { return `ontolin-${side}-width` }

  set(side, width) { document.documentElement.style.setProperty(`--${side}-width`, `${width}px`) }
}
