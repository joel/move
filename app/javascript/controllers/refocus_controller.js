import { Controller } from "@hotwired/stimulus"

// Restores keyboard/AT focus after a Turbo Stream re-renders the control the
// user activated (#727 — the B1 in-place unpacking toggles). Submitting a
// button_to disables its button mid-flight, which drops focus to <body>
// BEFORE the stream lands, so neither replace nor morph can preserve it.
// Capture the submitter's stable id at submit-start (only for forms inside
// this controller's element), then refocus that id once the submission ends
// and the stream has been applied.
//
// A form whose submission removes its own row can declare where focus goes
// instead (#1030 — the E3 checklist tap-loop):
//   data-refocus-to="<id>"   focus that element (or its first control) once
//                            the stream lands — a restored row's new home;
//   data-refocus-sibling     focus the nearest surviving identified sibling,
//                            next first, then previous — the next row to tick.
//                            A form with no identified sibling (the last row)
//                            and no submitter id is not tracked at all; on the
//                            checklist that tap completes the box and redirects.
// Both are captured at submit-start, while the form is still in the DOM, and
// tried before the ancestor fallback — but ONLY when the submission succeeded.
// A refused one (a 422 failure stream) leaves the form in place, so focus
// goes back to the form's own control instead (Codex #1033).
//
// Listeners are attached to document in connect() (not via data-action) so
// the Stimulus scope trap can't silently disable them; the element.contains
// guard keeps the capture scoped to this surface, and submit-end only consumes
// the capture for the very form that started it — an unrelated Turbo form
// finishing mid-flight must not clear a pending hand-off (#1035).
export default class extends Controller {
  connect() {
    this.pendingId = null
    this.form = null
    this.formId = null
    this.handoffIds = []
    this.ancestorIds = []
    this.onSubmitStart = (event) => {
      const submitter = event.detail?.formSubmission?.submitter
      const form = event.target
      if (!submitter || !this.element.contains(form)) return
      // Decide whether to track this submission BEFORE touching any state: an
      // untracked form starting while a tracked one is in flight must not wipe
      // the pending hand-off (#1043).
      const handoffIds = this.declaredHandoff(form)
      if (!submitter.id && handoffIds.length === 0) return
      this.handoffIds = handoffIds
      this.pendingId = submitter.id || null
      this.form = form
      this.formId = form.id || null
      // Fallback anchors: every identified ancestor, nearest first. Whichever
      // survives the stream hosts focus when the submitter itself was removed
      // — a bulk "Unpack photo" removes its own button (card survives), a
      // find-list row unpin removes the whole row (the list wrapper survives).
      this.ancestorIds = []
      let node = submitter.parentElement?.closest("[id]") ?? null
      while (node && this.element.contains(node)) {
        this.ancestorIds.push(node.id)
        node = node.parentElement?.closest("[id]") ?? null
      }
    }
    this.onSubmitEnd = (event) => {
      if (!this.form || event.target !== this.form) return
      const id = this.pendingId
      const handoff = event.detail?.success ? this.handoffIds : [this.formId]
      const hostIds = [...handoff, ...this.ancestorIds].filter(Boolean)
      this.pendingId = null
      this.form = null
      this.formId = null
      this.handoffIds = []
      this.ancestorIds = []
      if (!id && hostIds.length === 0) return
      // turbo:submit-end can fire BEFORE the response's streams render: a
      // morph preserves whatever we focus (node identity survives), but a
      // replace swaps the node out from under an early focus and drops it to
      // <body>. Watch the render window (~6 frames) and re-focus with fresh
      // lookups ONLY while focus is actually lost (on <body> or a detached
      // node) — a user who tabs or clicks onto a live element mid-window is
      // never overridden (Codex #733).
      const attempt = (triesLeft) => {
        const active = document.activeElement
        const focusLost = !active || active === document.body || !active.isConnected
        if (focusLost) {
          const host = hostIds.map((hid) => document.getElementById(hid)).find(Boolean)
          const target = (id && document.getElementById(id)) || this.focusableIn(host)
          target?.focus()
        }
        if (triesLeft > 0) requestAnimationFrame(() => attempt(triesLeft - 1))
      }
      requestAnimationFrame(() => requestAnimationFrame(() => attempt(6)))
    }
    document.addEventListener("turbo:submit-start", this.onSubmitStart)
    document.addEventListener("turbo:submit-end", this.onSubmitEnd)
  }

  // Declared hand-off targets for a form that removes itself (see above).
  declaredHandoff(form) {
    const ids = []
    if (form.dataset.refocusTo) ids.push(form.dataset.refocusTo)
    if (form.hasAttribute("data-refocus-sibling")) {
      const next = this.identifiedSibling(form, "nextElementSibling")
      const previous = this.identifiedSibling(form, "previousElementSibling")
      ids.push(next?.id, previous?.id)
    }
    return ids.filter(Boolean)
  }

  identifiedSibling(node, direction) {
    let sibling = node[direction]
    while (sibling && !sibling.id) sibling = sibling[direction]
    return sibling
  }

  // The host itself when it is a control, else its first control.
  focusableIn(host) {
    if (!host) return null
    return host.matches("button, a[href]") ? host : host.querySelector("button, a[href]")
  }

  disconnect() {
    document.removeEventListener("turbo:submit-start", this.onSubmitStart)
    document.removeEventListener("turbo:submit-end", this.onSubmitEnd)
  }
}
