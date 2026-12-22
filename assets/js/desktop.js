// In the techat desktop app only (docs/DESKTOP.md, "Notifications"): every
// few seconds the page asks this install what the person would have been
// pushed (`GET /desktop/notifications`, with the session cookie it already
// has) and hands the answer to the app through its one command for server
// pages, `desktop_notify`, which shows each item as a notification. The
// unread total on the app's icon is the page's own (the sidebar's count),
// handed over whenever it changes. The app grants that command to the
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

// The unread total the sidebar counts, as the page shows it (`#app-badge`,
// which LiveView keeps current); null when the page has none.
const pageUnread = () => {
  const count = Number.parseInt(document.getElementById("app-badge")?.dataset.count ?? "", 10)
  return Number.isInteger(count) && count >= 0 ? count : null
}

// The one test for techat's desktop app: Tauri defines this on every page
// its webview shows. The app is not sniffed from the user agent. app.js
// marks the page with it (`html[data-desktop-app]`), and everything else
// (the DesktopApp hook, the Notifications page, the CSS) reads that.
export const inDesktopApp = "__TAURI_INTERNALS__" in window

export const startDesktopNotifications = () => {
  const invoke = window.__TAURI_INTERNALS__?.invoke
  if (!inDesktopApp || typeof invoke !== "function") return
  // Only a signed-in page carries the unread total.
  const badge = document.getElementById("app-badge")
  if (!badge) return

  let stopped = false
  const tell = async args => {
    if (stopped) return false
    try {
      await invoke("desktop_notify", {items: [], unread: pageUnread(), skipped: 0, skippedMore: false, ...args})
      return true
    } catch (_error) {
      // An app without the command (an older build) or one that refuses
      // this page: stop.
      stopped = true
      return false
    }
  }

  // The badge follows the page's own count, so the server never counts it
  // again for the app.
  let shownUnread = null
  const showUnread = () => {
    const unread = pageUnread()
    if (unread === null || unread === shownUnread) return
    shownUnread = unread
    tell({unread})
  }
  new MutationObserver(showUnread).observe(badge, {attributes: true, attributeFilter: ["data-count"]})
  showUnread()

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
    const skipped = Number.isInteger(feed.skipped) && feed.skipped > 0 ? feed.skipped : 0

    // What came while the computer slept is one notification, not a replay.
    if ((items.length > 0 || skipped > 0) && !(await tell({items, skipped, skippedMore: feed.skipped_more === true}))) {
      return null
    }
    if (feed.cursor !== undefined && feed.cursor !== null) writeCursor(feed.cursor)
    return stopped ? null : POLL_MS
  }

  const loop = async () => {
    const wait = await tick()
    if (wait !== null) setTimeout(loop, wait)
  }

  loop()
}
