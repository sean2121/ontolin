import { Controller } from "@hotwired/stimulus"

// Small form helpers: submit on change or shortcut, debounce a search box,
// close the dialog a form sits in, clear a form once it has been sent.
export default class extends Controller {
  submit() { this.element.requestSubmit() }

  debounce() {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.submit(), 180)
  }

  close() { this.element.closest("[popover]")?.hidePopover() }

  reset(event) { if (event.detail.success) this.element.reset() }

  // A sent form that stays on the page (an applied proposal in the assistant's log) cannot be sent twice.
  done(event) {
    if (!event.detail.success) return
    this.element.classList.add("done")
    for (const control of this.element.querySelectorAll("button, input")) control.disabled = true
  }
}
