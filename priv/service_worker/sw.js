// techat's service worker, served at /sw.js. It shows the notifications the
// server pushes, sets the installed app's badge to the unread total a push
// carries, opens the right page when one is tapped, and tells the
// server when the browser renews its push subscription. Nothing else:
// it caches no pages and no data, because every page is for a signed-in
// member and is sent with Cache-Control: no-store.

// The page a notification may open: a path on this install, as a full URL.
// Anything else (another site, "//host", "/\host", a scheme, a malformed
// address, not text at all) opens the home page instead.
function sameOriginUrl(raw, origin) {
  const home = origin + "/"
  if (typeof raw !== "string" || raw.length > 2048) return home
  if (!raw.startsWith("/") || raw.startsWith("//") || raw.startsWith("/\\")) return home
  let url
  try {
    url = new URL(raw, origin)
  } catch (_error) {
    return home
  }
  return url.origin === origin ? url.href : home
}

self.addEventListener("push", event => {
  let data = {}
  try {
    data = event.data ? event.data.json() : {}
  } catch (_error) {
    data = {}
  }

  const title = typeof data.title === "string" && data.title !== "" ? data.title : "techat"
  const tag = typeof data.tag === "string" && data.tag !== "" ? data.tag : undefined

  event.waitUntil(
    Promise.all([
      self.registration.showNotification(title, {
        body: typeof data.body === "string" ? data.body : "",
        icon: "/images/icon-192.png",
        // A later push for the same conversation replaces this one and alerts again.
        tag: tag,
        renotify: tag !== undefined,
        data: {path: typeof data.url === "string" ? data.url : "/"},
      }),
      setBadge(data.unread),
    ])
  )
})

// The installed app's icon shows the unread total the push carries, while
// the app is closed. Where there is no badge, or it fails, nothing changes.
function setBadge(count) {
  if (!Number.isInteger(count) || count < 0) return Promise.resolve()
  const nav = self.navigator
  try {
    if (count === 0 && nav && typeof nav.clearAppBadge === "function") {
      return nav.clearAppBadge().catch(() => {})
    }
    if (count > 0 && nav && typeof nav.setAppBadge === "function") {
      return nav.setAppBadge(count).catch(() => {})
    }
  } catch (_error) {}
  return Promise.resolve()
}

self.addEventListener("notificationclick", event => {
  event.notification.close()
  const origin = self.location.origin
  const path = event.notification.data && event.notification.data.path
  const target = sameOriginUrl(path, origin)

  event.waitUntil(
    (async () => {
      const windows = await self.clients.matchAll({type: "window", includeUncontrolled: true})
      const open = windows.find(client => new URL(client.url).origin === origin)

      if (open) {
        const focused = await open.focus()
        try {
          await (focused || open).navigate(target)
          return
        } catch (_error) {
          // A window this worker does not control cannot be navigated from
          // here; open the page in a new one instead.
        }
      }

      await self.clients.openWindow(target)
    })()
  )
})

// The browser renewed (or dropped) this site's push subscription. Without
// telling the server, every push would go to the old endpoint and the
// device would quietly stop getting notifications. Subscribe again if the
// browser did not, with the key the old subscription used, and send the new
// one to /push/renew, which swaps the device row of the member signed in
// (by the session cookie). The old endpoint names the device; when the
// browser no longer knows it, the server takes the device this session
// turned on.
function keyText(buffer) {
  const bytes = new Uint8Array(buffer)
  let text = ""
  for (const byte of bytes) text += String.fromCharCode(byte)
  return btoa(text).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "")
}

self.addEventListener("pushsubscriptionchange", event => {
  event.waitUntil(
    (async () => {
      const old = event.oldSubscription
      let renewed = event.newSubscription
      const key = (renewed || old)?.options?.applicationServerKey
      if (!renewed) {
        if (!key) return
        renewed = await self.registration.pushManager.subscribe({
          userVisibleOnly: true,
          applicationServerKey: key,
        })
      }
      const json = renewed.toJSON()
      const usedKey = renewed.options?.applicationServerKey || key
      const body = {endpoint: json.endpoint, keys: json.keys}
      if (usedKey) body.key = keyText(usedKey)
      if (old && old.endpoint) body.old_endpoint = old.endpoint
      await fetch("/push/renew", {
        method: "POST",
        credentials: "same-origin",
        headers: {"content-type": "application/json"},
        body: JSON.stringify(body),
      })
    })().catch(() => {})
  )
})
