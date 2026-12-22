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

  // An approved proposal cannot be sent twice. One shown in the assistant's log leaves it, unless it answers
  // something the reader wrote: that one stays as part of the conversation, folded to a line (.done).
  done(event) {
    if (!event.detail.success) return
    const message = this.element.closest(".msg")
    if (message && !message.dataset.user) return message.remove()
    this.element.classList.add("done")
    for (const control of this.element.querySelectorAll("button, input")) control.disabled = true
  }
}
