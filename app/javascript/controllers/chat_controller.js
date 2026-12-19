import { Controller } from "@hotwired/stimulus"

// The assistant's log: kept in this browser per project, so it survives a reload,
// and sent along with each message so that the assistant knows what was said before.
export default class extends Controller {
  static targets = ["log", "history"]
  static values = { key: String }

  static KEEP = 40 // exchanges kept in the browser
  static SEND = 8  // earlier exchanges sent with a message

  connect() {
    if (!this.logTarget.children.length) this.restore()
    this.observer = new MutationObserver(() => this.save())
    this.observer.observe(this.logTarget, { childList: true, subtree: true, attributes: true, attributeFilter: ["class", "disabled"] })
  }

  disconnect() { this.observer?.disconnect() }

  restore() {
    const saved = localStorage.getItem(this.keyValue)
    if (!saved) return
    this.logTarget.innerHTML = saved
    // Forms were saved with the token of an earlier visit.
    const token = document.querySelector('meta[name="csrf-token"]')?.content
    if (token) for (const input of this.logTarget.querySelectorAll('input[name="authenticity_token"]')) input.value = token
  }

  save() {
    const messages = [...this.logTarget.children]
    for (const old of messages.slice(this.constructor.KEEP)) old.remove() // newest first
    try {
      if (this.logTarget.children.length) localStorage.setItem(this.keyValue, this.logTarget.innerHTML)
      else localStorage.removeItem(this.keyValue)
    } catch { /* storage full or unavailable: the log simply is not kept */ }
  }

  // Before a message is sent: what was said before, oldest first.
  remember() {
    const earlier = [...this.logTarget.querySelectorAll(".msg[data-user]")].slice(0, this.constructor.SEND).reverse()
    this.historyTarget.value = JSON.stringify(earlier.map((m) => ({ user: m.dataset.user, assistant: m.dataset.assistant })))
  }

  clear() {
    this.logTarget.replaceChildren()
    localStorage.removeItem(this.keyValue)
  }
}
