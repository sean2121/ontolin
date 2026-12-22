import { Controller } from "@hotwired/stimulus"

// The menus of the top bar. The browser keeps one of them open at a time (they share a name);
// this closes the open one after a click on one of its items, or anywhere outside the menus.
export default class extends Controller {
  close() {
    for (const menu of this.element.querySelectorAll("details[open]")) menu.open = false
  }

  closeOutside(event) {
    if (!this.element.contains(event.target)) this.close()
  }
}
