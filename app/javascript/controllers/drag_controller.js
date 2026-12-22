import { Controller } from "@hotwired/stimulus"

// Moves a term in a sidebar tree by dragging its row onto another row.
// The move is sent as a proposal (from where, to where) and shown as a diff to approve, like every edit.
export default class extends Controller {
  static targets = ["form"]

  start(event) {
    const row = event.target.closest(".row[draggable=true]")
    if (!row) return
    this.dragged = row
    event.dataTransfer.effectAllowed = "move"
    event.dataTransfer.setData("text/plain", row.dataset.id)
  }

  over(event) {
    const row = this.target(event)
    if (!row) return
    event.preventDefault() // allows the drop
    row.classList.add("drop")
  }

  leave(event) {
    event.target.closest?.(".row")?.classList.remove("drop")
  }

  drop(event) {
    const row = this.target(event)
    if (!row) return
    event.preventDefault()
    row.classList.remove("drop")
    this.field("term").value = this.dragged.dataset.id
    this.field("from").value = this.parentOf(this.dragged)?.dataset.id || ""
    this.field("to").value = row.dataset.id
    this.formTarget.requestSubmit()
  }

  end() {
    this.dragged = null
    for (const row of this.element.querySelectorAll(".row.drop")) row.classList.remove("drop")
  }

  // The row under the pointer, when the dragged term can go there: a row that takes terms,
  // other than the dragged one, its present parent, and the rows below it.
  target(event) {
    const row = event.target.closest?.(".row[data-drop]")
    if (!row || !this.dragged) return null
    if (this.dragged.closest("li").contains(row) || row === this.parentOf(this.dragged)) return null
    return row
  }

  // The row a row sits under in the tree; null at the top.
  parentOf(row) {
    return row.closest("li").parentElement.closest("li")?.querySelector(".row") || null
  }

  field(name) {
    return this.formTarget.querySelector(`[name="move[${name}]"]`)
  }
}
