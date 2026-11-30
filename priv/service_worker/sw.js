// techat's service worker, served at /sw.js. It shows the notifications the
// server pushes and opens the right page when one is tapped. Nothing else:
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
    self.registration.showNotification(title, {
      body: typeof data.body === "string" ? data.body : "",
      icon: "/images/icon-192.png",
      // A later push for the same conversation replaces this one and alerts again.
      tag: tag,
      renotify: tag !== undefined,
      data: {path: typeof data.url === "string" ? data.url : "/"},
    })
  )
})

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
