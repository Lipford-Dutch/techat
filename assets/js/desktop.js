// In the techat desktop app only (docs/DESKTOP.md, "Notifications"): every
// few seconds the page asks this install what the person would have been
// pushed (`GET /desktop/notifications`, with the session cookie it already
// has) and hands the answer to the app through its one command for server
// pages, `desktop_notify`, which shows each item as a notification and the
// unread total on the app's icon. The app grants that command to the
// server in use only, and it can do nothing else.
//
// In a browser, or before anyone signs in, this does nothing. The cursor
// is kept for the tab's life (`sessionStorage`), so a reload neither
// repeats nor drops an item; a new window starts from now.

const POLL_MS = 5000
const SLOW_MS = 60000
const CURSOR_KEY = "techat:desktop-cursor"

const readCursor = () => {
  try { return sessionStorage.getItem(CURSOR_KEY) } catch (_error) { return null }
}

const writeCursor = cursor => {
  try { sessionStorage.setItem(CURSOR_KEY, String(cursor)) } catch (_error) {}
}

export const startDesktopNotifications = () => {
  const invoke = window.__TAURI_INTERNALS__?.invoke
  if (!window.isTauri || typeof invoke !== "function") return
  // Only a signed-in page carries the unread total.
  if (!document.getElementById("app-badge")) return

  let lastUnread = null

  const tick = async () => {
    const cursor = readCursor()
    const path = cursor ? `/desktop/notifications?after=${encodeURIComponent(cursor)}` : "/desktop/notifications"
    let response
    try {
      response = await fetch(path, {
        headers: {"x-techat-desktop": "1", accept: "application/json"},
        credentials: "same-origin",
        cache: "no-store",
      })
    } catch (_error) {
      return POLL_MS
    }
    // Signed out or deactivated: nothing more to ask until the page changes.
    if (response.status === 401 || response.status === 403) return null
    if (response.status === 429) return SLOW_MS
    if (!response.ok) return POLL_MS

    let feed
    try { feed = await response.json() } catch (_error) { return POLL_MS }
    const items = Array.isArray(feed.items) ? feed.items : []
    const unread = Number.isInteger(feed.unread) ? feed.unread : null

    if (items.length > 0 || unread !== lastUnread) {
      try {
        await invoke("desktop_notify", {items, unread})
      } catch (_error) {
        // An app without the command (an older build) or one that refuses
        // this page: stop asking.
        return null
      }
      lastUnread = unread
    }
    if (feed.cursor !== undefined && feed.cursor !== null) writeCursor(feed.cursor)
    return POLL_MS
  }

  const loop = async () => {
    const wait = await tick()
    if (wait !== null) setTimeout(loop, wait)
  }

  loop()
}
