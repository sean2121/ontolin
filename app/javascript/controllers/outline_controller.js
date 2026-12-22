import { Controller } from "@hotwired/stimulus"

// Keeps the sidebar tree in step with the term shown in the main pane:
// marks its row, and opens the branches leading to it after in-page navigation.
export default class extends Controller {
  static targets = ["here"]

  hereTargetConnected(here) {
    here.dataset.reveal ? this.reveal(here) : this.mark()
  }

  mark() {
    const id = this.hasHereTarget ? this.hereTarget.dataset.id : null
    for (const row of this.element.querySelectorAll(".sidebar .row")) {
      row.classList.toggle("current", !!id && row.dataset.id === id)
    }
  }

  // Tree levels are loaded when opened, so walk down the path one level at a time.
  async reveal(here) {
    const tab = this.element.querySelector(`input[name="tab"][value="${here.dataset.tab}"]`)
    let scope = this.element.querySelector(`[data-panel="${here.dataset.tab}"]`)
    if (tab && scope) {
      tab.checked = true
      for (const id of JSON.parse(here.dataset.path)) {
        await this.loaded(scope)
        const row = [...scope.querySelectorAll(".row")].find((r) => r.dataset.id === id)
        if (row?.parentElement.tagName !== "DETAILS") break
        scope = row.parentElement
        scope.open = true
      }
      await this.loaded(scope)
    }
    this.mark()
  }

  loaded(scope) {
    const frame = scope.querySelector(":scope > turbo-frame")
    if (!frame || frame.hasAttribute("complete")) return
    frame.loading = "eager"
    return new Promise((done) => frame.addEventListener("turbo:frame-load", done, { once: true }))
  }

  // The + of a tree row: fills the sidebar's dialog in for that row and opens it.
  add(event) {
    event.preventDefault()
    const dialog = document.getElementById("dlg-tree-add")
    const field = (name) => dialog.querySelector(`[name="op[${name}]"]`)
    dialog.querySelector("h2").textContent = event.params.title
    field("action").value = event.params.op
    field("target").value = event.params.under
    field("subject").value = ""
    // A row whose new term may go without an id (a concept, a scheme) brings the hint that says so.
    field("subject").required = !event.params.hint
    field("subject").placeholder = event.params.hint || "UpperCamelCase"
    field("text").value = ""
    dialog.showPopover()
    field("subject").focus()
  }

  dismiss(event) { event.target.closest(".error").remove() }
}
