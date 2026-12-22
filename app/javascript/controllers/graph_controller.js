import { Controller } from "@hotwired/stimulus"

// Drag the graph to move it; the wheel scrolls a graph taller than its frame; a button shows it large.
export default class extends Controller {
  static targets = ["view", "canvas"]

  // The term is in the middle of the drawing: a drawing wider than its frame starts centred on it.
  connect() { this.center() }

  grab(event) {
    if (event.button !== 0) return
    this.from = { x: event.clientX, y: event.clientY, left: this.x, top: this.y }
    this.dragged = false
  }

  drag(event) {
    if (!this.from) return
    const dx = event.clientX - this.from.x, dy = event.clientY - this.from.y
    if (Math.abs(dx) + Math.abs(dy) > 4) this.dragged = true
    // Free movement, as long as a corner of the graph stays in the frame.
    if (this.dragged) this.place(this.from.left + dx, this.from.top + dy, 80)
  }

  release() { this.from = null }

  // A drag that ends on a term must not open it.
  click(event) {
    if (this.dragged) event.preventDefault()
    this.dragged = false
  }

  // Scrolls only while there is more graph in that direction; otherwise the page scrolls as usual.
  wheel(event) {
    const before = this.y
    const hidden = this.size.height - this.viewTarget.clientHeight
    if (hidden <= 0 || before > 0 || before < -hidden) return
    this.y = Math.min(0, Math.max(-hidden, before - event.deltaY))
    if (this.y !== before) { event.preventDefault(); this.show() }
  }

  enlarge() { this.element.classList.toggle("large"); this.center() }
  shrink() { this.element.classList.remove("large"); this.center() }

  center() {
    this.place(0, 0)
    const view = this.viewTarget.getBoundingClientRect(), canvas = this.size
    if (canvas.width > view.width) this.place(view.left + view.width / 2 - (canvas.left + canvas.width / 2), 0)
  }

  place(x, y, keep = 0) {
    const view = this.viewTarget, canvas = this.size
    const within = (value, frame, size) => Math.min(frame - keep, Math.max(keep - size, value))
    this.x = keep ? within(x, view.clientWidth, canvas.width) : x
    this.y = keep ? within(y, view.clientHeight, canvas.height) : y
    this.show()
  }

  // The drawing is an <svg>, which has no offsetWidth / offsetHeight.
  get size() { return this.canvasTarget.getBoundingClientRect() }

  show() { this.canvasTarget.style.translate = `${this.x}px ${this.y}px` }
}
