// Moving through a room's messages, or a thread's, by keyboard
// (docs/DESIGN.md, "Keyboard"). A list of messages is one Tab stop: the
// element marked data-message-keys holds the messages (li[data-message-id],
// list items), and exactly one of them has tabindex="0", the one
// that last had focus, else the newest. Up and Down move between them, Home
// and End go to the first loaded and the newest. Tab (or Option+Tab, which
// Safari needs for links) from a message goes into its own links and
// buttons and then out of the list; Shift+Tab reverses. Escape anywhere in the list goes to its composer
// (data-composer). On a message, with no modifier held: R replies in its
// thread, E edits it when it is yours, P pins or unpins it, Enter opens its
// thread. A key works by clicking the button that does the same (marked
// data-key-reply, data-key-edit, data-key-pin), so the server hears the
// same event a pointer sends and decides as it always does; a message with
// no such button ignores the key. Up in an empty composer edits your last
// message in view (the composer sends techat:edit-last).

const ITEM = "li[data-message-id]"
const GROUP = "[data-message-keys]"
const FOCUSABLE = "a[href], button, input, select, textarea, summary, [tabindex]"

// The message each list last had focus on, by the list's id.
const remembered = new Map()
// Where focus goes when an edit box closes, by message id: the composer
// whose Up opened it. Otherwise it goes back to the message.
const editReturn = new Map()
// The element that last took focus in a list, and where focus goes should
// it be removed while it has focus.
let last = null

const items = group => Array.from(group.querySelectorAll(ITEM))
const itemOf = el => {
  const item = el instanceof Element ? el.closest(ITEM) : null
  return item && item.closest(GROUP) ? item : null
}

// The list's one Tab stop: the message that last had focus, if it is still
// there, else the newest. Every other message is out of the Tab order.
export const currentItem = group => {
  const all = items(group)
  if (all.length === 0) return null
  const id = remembered.get(group.id)
  const current = (id && all.find(li => li.id === id)) || all.at(-1)
  for (const li of all) {
    const want = li === current ? 0 : -1
    if (li.tabIndex !== want) li.tabIndex = want
  }
  return current
}

const makeCurrent = item => {
  const group = item.closest(GROUP)
  remembered.set(group.id, item.id)
  currentItem(group)
}

const typingIn = el => el instanceof HTMLElement &&
  (el.isContentEditable || ["INPUT", "TEXTAREA", "SELECT"].includes(el.tagName))

const visible = el => el.checkVisibility()

// Moves focus to a message and brings it into view without moving the page.
const focusItem = item => {
  makeCurrent(item)
  item.focus({preventScroll: true})
  item.scrollIntoView({block: "nearest"})
}

// What Tab reaches, in order: every focusable element the browser would
// stop at, the messages that are not the list's stop left out.
const stops = () => Array.from(document.querySelectorAll(FOCUSABLE)).filter(el =>
  el.tabIndex >= 0 && !el.disabled && !el.closest("[inert]") && visible(el))

// Tab and Shift+Tab: a list's messages other than its stop, and all that is
// in them, are passed over. Coming back into a list from below lands on the
// stop itself, not its last button. Option+Tab (Alt) moves the same way:
// Safari and the desktop app reach links only with it, and an Alt+Tab
// that switches apps never reaches the page (#161).
const onTab = e => {
  if (e.key !== "Tab" || e.defaultPrevented || e.ctrlKey || e.metaKey) return
  if (document.querySelector("dialog[open]")) return
  const from = document.activeElement
  if (!from || from === document.body) return
  document.querySelectorAll(GROUP).forEach(currentItem)
  const list = stops()
  const dir = e.shiftKey ? -1 : 1
  let at = list.indexOf(from)
  if (at < 0) {
    // Focus is on something Tab does not stop at (a heading given focus):
    // start from where it sits in the page.
    const after = list.findIndex(el => from.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_FOLLOWING)
    at = (after < 0 ? list.length : after) - (dir > 0 ? 1 : 0)
  }
  const natural = list[at + dir]
  if (!natural || (!itemOf(natural) && !itemOf(from))) return
  let target = null
  for (let i = at + dir; i >= 0 && i < list.length; i += dir) {
    const el = list[i]
    const item = itemOf(el)
    if (!item) { target = el; break }
    if (item.tabIndex !== 0) continue
    target = dir < 0 && !item.contains(from) ? item : el
    break
  }
  if (!target || target === natural) return
  e.preventDefault()
  if (target.matches(ITEM)) focusItem(target)
  else target.focus()
}

// Waits for the thread panel of `thread` to be on the page, then focuses
// its reply box, or its title when there is no reply box.
const intoThread = (thread, reply) => {
  let frames = 120
  const wait = () => {
    const title = document.getElementById(`thread-title-${thread}`)
    if (!title) return frames-- > 0 && requestAnimationFrame(wait)
    const box = reply && document.getElementById("thread-composer-body")
    ;(box || title).focus()
  }
  requestAnimationFrame(wait)
}

const threadOf = link => link?.getAttribute("href")?.match(/\/threads\/(\d+)/)?.[1]

const onKey = e => {
  if (e.defaultPrevented || e.isComposing) return
  const target = e.target
  const group = target instanceof Element ? target.closest(GROUP) : null
  // A dialog opened from a message (a picture full size) keeps its keys.
  if (!group || target.closest("dialog")) return
  if (e.key === "Escape") {
    // An edit box and an open menu keep their own Escape.
    if (typingIn(target)) return
    const composer = document.getElementById(group.dataset.composer || "")
    if (!composer || !visible(composer)) return
    e.preventDefault()
    e.stopPropagation()
    composer.focus()
    return
  }
  if (!target.matches(ITEM) || e.altKey || e.ctrlKey || e.metaKey) return
  const all = items(group).filter(visible)
  const at = all.indexOf(target)
  const move = to => {
    if (!to || to === target) return
    e.preventDefault()
    focusItem(to)
  }
  if (e.shiftKey) return
  switch (e.key) {
    case "ArrowUp": return move(all[at - 1])
    case "ArrowDown": return move(all[at + 1])
    case "Home": return move(all[0])
    case "End": return move(all.at(-1))
  }
  const key = e.key.length === 1 ? e.key.toLowerCase() : e.key
  if (key === "e") {
    const edit = target.querySelector("[data-key-edit]")
    if (!edit) return
    e.preventDefault()
    editReturn.set(target.dataset.messageId, target.id)
    edit.click()
  } else if (key === "p") {
    const pin = target.querySelector("[data-key-pin]")
    if (!pin) return
    e.preventDefault()
    pin.click()
  } else if (key === "r" || key === "Enter") {
    const reply = key === "r"
    if (group.dataset.messageKeys === "thread") {
      // Already in its thread: R goes to the reply box, Enter does nothing.
      const box = document.getElementById(group.dataset.composer || "")
      if (!reply || !box) return
      e.preventDefault()
      box.focus()
      return
    }
    const link = target.querySelector("[data-key-reply]")
    const thread = threadOf(link)
    if (!thread) return
    e.preventDefault()
    link.click()
    intoThread(thread, reply)
  }
}

// Up in an empty composer: the composer asks for the edit box on your last
// message in its list, if that message is in view.
const onEditLast = e => {
  const composer = e.target
  const group = composer.id && document.querySelector(`${GROUP}[data-composer="${composer.id}"]`)
  if (!group) return
  const mine = items(group).findLast(li => li.dataset.own === "true" && !li.dataset.removed)
  const edit = mine?.querySelector("[data-key-edit]")
  if (!edit) return
  const view = group.getBoundingClientRect()
  const box = mine.getBoundingClientRect()
  if (box.bottom <= view.top || box.top >= view.bottom) return
  e.preventDefault()
  editReturn.set(mine.dataset.messageId, composer.id)
  edit.click()
}

// Remembers what took focus in a list, so a click or a tap makes that
// message the list's stop, and so focus has somewhere to go if what held
// it is taken away: an edit box saved or cancelled gives it back to where
// the edit started; a message removed gives it to its neighbour.
const onFocusIn = e => {
  const item = itemOf(e.target)
  if (!item) { last = null; return }
  makeCurrent(item)
  if (e.target.matches("textarea[id*=edit-body-]")) {
    const id = item.dataset.messageId
    last = {el: e.target, to: () => document.getElementById(editReturn.get(id) || item.id), done: () => editReturn.delete(id)}
  } else {
    const all = items(item.closest(GROUP))
    const at = all.indexOf(item)
    const near = [item, all[at + 1], all[at - 1]].filter(Boolean).map(li => li.id)
    last = {el: e.target, to: () => near.map(id => document.getElementById(id)).find(Boolean)}
  }
}

const restore = () => {
  document.querySelectorAll(GROUP).forEach(currentItem)
  if (!last || last.el.isConnected) return
  const lost = !document.activeElement || document.activeElement === document.body
  const then = last
  last = null
  const to = lost && then.to()
  then.done?.()
  if (!to) return
  if (to.matches(ITEM)) focusItem(to)
  else to.focus()
}

let pending = false
const observer = new MutationObserver(() => {
  if (pending) return
  pending = true
  queueMicrotask(() => { pending = false; restore() })
})

export const installMessageKeys = () => {
  window.addEventListener("keydown", onTab)
  document.addEventListener("keydown", onKey)
  document.addEventListener("techat:edit-last", onEditLast)
  document.addEventListener("focusin", onFocusIn)
  const watch = () => observer.observe(document.body, {childList: true, subtree: true})
  if (document.body) watch()
  else document.addEventListener("DOMContentLoaded", watch)
}
