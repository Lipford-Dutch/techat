// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// You can include dependencies in two ways.
//
// The simplest option is to put them in assets/vendor and
// import them using relative paths:
//
//     import "../vendor/some-package.js"
//
// Alternatively, you can `npm install some-package --prefix assets` and import
// them using a path starting with the package name:
//
//     import "some-package"
//
// If you have dependencies that try to import CSS, esbuild will generate a separate `app.css` file.
// To load it, simply add a second `<link>` to your `root.html.heex` file.

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"
// Establish Phoenix Socket and LiveView configuration.
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/techat"
import topbar from "../vendor/topbar"
import {installMessageKeys} from "./message_keys"
import {inDesktopApp, startDesktopNotifications} from "./desktop"

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
// Sent each time a LiveView joins: the browser's time zone, so times show in
// the viewer's zone; the newest message the page already holds, so a room
// that reconnects is sent what it missed and nothing twice; whether that is
// the room's newest (not a page of older ones); whether the window has
// focus, so a room opened in the background is not marked read; whether the
// list is at its bottom, so what arrived while scrolled up stays unread; and
// which messages have an edit open, so the edit comes back.
// The Phoenix socket also calls this, with no element, for its own connect
// parameters: then only the CSRF token, which the session needs.
const connectParams = el => {
  if (!el) return {_csrf_token: csrfToken}
  const ids = Array.from(el.querySelectorAll("#messages [data-message-id]"), m => Number(m.dataset.messageId))
  return {
    _csrf_token: csrfToken,
    time_zone: Intl.DateTimeFormat().resolvedOptions().timeZone,
    hour_cycle: Intl.DateTimeFormat(undefined, {hour: "numeric"}).resolvedOptions().hourCycle,
    last_message_id: ids.length > 0 ? Math.max(...ids) : null,
    following: !el.querySelector("#room-not-latest"),
    focused: document.hasFocus() && !document.hidden,
    // The message the room's "New" line was first shown above, so it stays
    // put after a reconnect, and whether the room has been seen to its end.
    new_line_id: el.querySelector("#message-scroller")?.dataset.newLine ?? null,
    caught_up: el.querySelector("#message-scroller")?.dataset.caughtUp ?? null,
    at_bottom: el.querySelector("#message-scroller")?.atBottom ?? null,
    editing: Array.from(el.querySelectorAll("#messages textarea[id^=edit-body-]"), t => t.id.slice(10)),
  }
}
// The message lists of a room and a thread are logs (role="log") that a
// screen reader reads out as messages arrive, but not the history: the page
// renders them quiet (aria-live="off") and they speak ("polite") a moment
// after they settle. Loading older messages or replies (a button marked
// data-loads-older, or the room's scroll near the top), a reconnect and the
// first render quiet them again until the new rows are in. `this.js()`
// keeps the attribute across the server's patches.
const QUIET_MS = 1000
const LiveLog = {
  mounted() {
    this.quietUntilSettled()
    this.onOlder = () => this.quietUntilSettled()
    this.el.addEventListener("techat:loading-older", this.onOlder)
    this.onClick = e => { if (e.target.closest?.("[data-loads-older]")) this.quietUntilSettled() }
    document.addEventListener("click", this.onClick, true)
  },
  updated() { if (this.quiet) this.quietUntilSettled() },
  disconnected() { this.quietUntilSettled() },
  reconnected() { this.quietUntilSettled() },
  destroyed() {
    clearTimeout(this.timer)
    document.removeEventListener("click", this.onClick, true)
  },
  quietUntilSettled() {
    this.quiet = true
    this.js().setAttribute(this.el, "aria-live", "off")
    clearTimeout(this.timer)
    this.timer = setTimeout(() => {
      this.quiet = false
      this.js().setAttribute(this.el, "aria-live", "polite")
    }, QUIET_MS)
  },
}

// Closes a `<details>` popover on outside click, on Escape (in capture phase,
// so an open header or account popover closes before a thread panel or mobile
// sidebar drawer underneath), or when navigating via a link inside it. A
// click in an open dialog (the confirm dialog a control in the popover
// opened) is not outside it. Opening one popover, by mouse or keyboard,
// closes any other.
const Popover = {
  mounted() {
    this.onPointerDown = e => {
      if (!this.el.open || this.el.contains(e.target)) return
      if (e.target instanceof Element && e.target.closest("dialog[open]")) return
      this.el.open = false
    }
    this.onKeyDown = e => {
      if (e.key !== "Escape" || !this.el.open) return
      e.preventDefault()
      e.stopImmediatePropagation()
      this.el.open = false
      this.el.querySelector("summary")?.focus()
    }
    // A click on the summary, which Enter and Space on it make too, comes
    // just before it opens: then any other popover closes.
    this.onClick = e => {
      if (this.el.open && e.target.closest("a[href]")) this.el.open = false
      if (!this.el.open && e.target.closest("summary")?.parentElement === this.el) {
        document.querySelectorAll("details[open][phx-hook=Popover]").forEach(other => {
          if (other !== this.el) other.open = false
        })
      }
    }
    document.addEventListener("pointerdown", this.onPointerDown)
    window.addEventListener("keydown", this.onKeyDown, true)
    this.el.addEventListener("click", this.onClick)
  },
  destroyed() {
    document.removeEventListener("pointerdown", this.onPointerDown)
    window.removeEventListener("keydown", this.onKeyDown, true)
    this.el.removeEventListener("click", this.onClick)
  },
}

// The installed app's icon shows the unread total the sidebar counts
// (`data-count` on `#app-badge`), set whenever it changes and cleared at
// zero. A browser with no badge, or one that refuses, is left as it is.
const AppBadge = {
  mounted() { this.show() },
  updated() { this.show() },
  show() {
    const count = Number.parseInt(this.el.dataset.count, 10)
    if (!Number.isInteger(count) || count < 0 || count === this.shown) return
    this.shown = count
    try {
      if (count === 0 && typeof navigator.clearAppBadge === "function") {
        navigator.clearAppBadge().catch(() => {})
      } else if (count > 0 && typeof navigator.setAppBadge === "function") {
        navigator.setAppBadge(count).catch(() => {})
      }
    } catch (_error) {}
  },
}

// techat's desktop app (`inDesktopApp`, desktop.js). What the app cannot do
// is hidden by CSS under this attribute (the account menu's "Install the
// app"), and the Notifications page reads it. Set before any LiveView joins.
if (inDesktopApp) document.documentElement.setAttribute("data-desktop-app", "")

// Tells the page's LiveView, once it has joined (and again after it joins
// anew), that it runs in the desktop app, as the getting-started strip's
// hook tells it the browser runs installed: the strip leaves out what the
// app cannot do, and Members says where its invite links work.
const DesktopApp = {
  mounted() { this.report() },
  reconnected() { this.report() },
  report() {
    if (inDesktopApp) this.pushEvent("desktop_app", {}).catch(() => {})
  },
}

// Where a WebSocket cannot get through, Phoenix falls back to long polling
// and remembers that for as long as the tab lives, so one restart of the
// server could leave a tab polling for days. Here every load tries a
// WebSocket first, and `stayOnWebSocket` below brings a polling page back.
const forgetLongPoll = () => {
  try { sessionStorage.removeItem("phx:fallback:LongPoll") } catch (_error) {}
}
forgetLongPoll()

const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  // A hidden tab (or a desktop app's hidden window) reconnects too, so its
  // unread count and title stay true.
  reconnectWhenHidden: true,
  params: connectParams,
  hooks: {...colocatedHooks, AppBadge, DesktopApp, LiveLog, Popover},
})

// Show progress bar on live navigation and form submits
// The bar takes the theme's brand color, so no color value lives here.
const brand = getComputedStyle(document.documentElement).getPropertyValue("--color-primary").trim()
topbar.config({barColors: {0: brand}, shadowColor: "transparent"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

// On a close with code 1000 LiveView takes it that the server left on
// purpose: it disconnects, waits a random 5 to 10 seconds and reloads,
// showing "Connection lost" meanwhile. The code is not to be trusted:
// WebKit (Safari, iPhones, the macOS desktop app) reports a dropped
// connection as 1000 too (#160). So the server is asked instead, and
// Phoenix's reconnect waits for its answer. It closes on purpose when this
// session ends (sign-out elsewhere, a new password, deactivation), and
// then this page answers with a redirect: reload at once and the server
// sends us to sign-in. Any other answer means the connection dropped:
// reconnect now and rejoin, as for any other drop. No answer (the server
// is down, or this page is going) leaves it to LiveView's delayed reload,
// as before. A close this page asked for, as on leaving it, is clean and
// not checked. This is registered before connecting so it runs before
// LiveView's own handler, the one call to reloadWithJitter that
// `closeReload` holds back.
let checkingSession = false
let closeReload = false
const phxSocket = liveSocket.getSocket()
const reloadWithJitter = liveSocket.reloadWithJitter.bind(liveSocket)
liveSocket.reloadWithJitter = (...args) => closeReload ? undefined : reloadWithJitter(...args)
phxSocket.onClose(async event => {
  if (event?.code !== 1000 || phxSocket.closeWasClean) return
  // LiveView's handler runs next, in this same turn; a failed join's
  // reload, later, still goes ahead.
  closeReload = true
  setTimeout(() => { closeReload = false })
  phxSocket.reconnectTimer.reset()
  if (checkingSession) return
  checkingSession = true
  try {
    const response = await fetch(window.location.href, {redirect: "manual", cache: "no-store"})
    if (response.type === "opaqueredirect") return window.location.reload()
    if (!phxSocket.closeWasClean && !phxSocket.isConnected()) phxSocket.reconnectTimer.scheduleTimeout()
  } catch (_error) {
    if (liveSocket.main && !phxSocket.closeWasClean) reloadWithJitter(liveSocket.main)
  } finally {
    checkingSession = false
  }
})

// A socket refused again and again while the server answers: most often
// the page was opened at an address the install does not accept (say
// http://127.0.0.1:4000 when it expects http://other-name:4000). After a
// few failed tries, if this page's origin is not the one the server names
// and the server answers /healthz, "Connection lost" says where to open it.
// Only a LiveView that joins counts as a working socket: a refused long
// poll opens and then errors, again and again.
const ORIGIN_HINT_AFTER = 3
let socketFailures = 0
const originHint = () => document.getElementById("origin-hint")
const liveConnected = () => document.querySelector("[data-phx-main].phx-connected") !== null
phxSocket.onOpen(() => setTimeout(() => {
  if (!liveConnected()) return
  socketFailures = 0
  originHint()?.setAttribute("hidden", "")
}, 1000))
phxSocket.onError(async () => {
  if (liveConnected()) return
  socketFailures += 1
  const hint = originHint()
  if (!hint) return
  const {scheme, host, port} = hint.dataset
  const defaultPort = {http: "80", https: "443"}[scheme]
  const expected = `${scheme}://${host}${port === defaultPort ? "" : `:${port}`}`
  if (socketFailures < ORIGIN_HINT_AFTER || !hint.hidden || expected === window.location.origin) return
  try {
    const response = await fetch("/healthz", {cache: "no-store"})
    if (!response.ok) return
  } catch (_error) {
    return // the server is not answering: the plain notice is right
  }
  const link = document.getElementById("origin-hint-link")
  if (link) {
    link.href = expected + window.location.pathname + window.location.search
    link.textContent = expected
  }
  hint.removeAttribute("hidden")
})

// A dropped connection is most often a blip: for this long, a page whose
// WebSocket worked retries only that. Past it (a network that now blocks
// WebSockets) long polling is tried as well.
const RETRY_WEBSOCKET_MS = 30_000
let downSince = null
phxSocket.onOpen(() => { downSince = null })
phxSocket.onClose(() => { downSince ??= Date.now() })
phxSocket.onError(() => { downSince ??= Date.now() })
// Phoenix reads this each time it connects.
Object.defineProperty(phxSocket, "longPollFallbackMs", {
  get: () => phxSocket.primaryPassedHealthCheck && Date.now() - (downSince ?? Date.now()) < RETRY_WEBSOCKET_MS
    ? null : 2500,
})

// Drops the connection and makes a new one at once, over a WebSocket.
const reconnectNow = () => {
  forgetLongPoll()
  phxSocket.replaceTransport(window.WebSocket)
  phxSocket.connect()
}

// On long polling, tries a WebSocket beside it now and then, less often the
// longer it fails, and moves over once one answers: never while files are
// being sent, which a new connection would lose.
const PROBE_FIRST_MS = 5_000
const PROBE_MAX_MS = 5 * 60_000
let probeEvery = PROBE_FIRST_MS
let probeTimer = null
const onLongPoll = () => phxSocket.transport === phxSocket.getLongPollTransport()
const probe = () => new Promise(resolve => {
  let ws
  try { ws = new WebSocket(phxSocket.endPointURL()) } catch (_error) { return resolve(false) }
  const done = answered => { clearTimeout(timer); ws.onclose = null; ws.close(); resolve(answered) }
  const timer = setTimeout(() => done(false), 5_000)
  // Phoenix's heartbeat: a proxy may open a WebSocket and pass nothing on.
  ws.onopen = () => ws.send(JSON.stringify([null, "0", "phoenix", "heartbeat", {}]))
  ws.onmessage = () => done(true)
  ws.onclose = () => done(false)
})
const scheduleProbe = (after = probeEvery) => {
  clearTimeout(probeTimer)
  probeTimer = setTimeout(stayOnWebSocket, after)
}
const stayOnWebSocket = async () => {
  if (!window.WebSocket || !onLongPoll()) return
  if (!document.querySelector("[data-upload-entry]") && await probe() && onLongPoll()) {
    probeEvery = PROBE_FIRST_MS
    return reconnectNow()
  }
  probeEvery = Math.min(probeEvery * 2, PROBE_MAX_MS)
  scheduleProbe()
}
phxSocket.onOpen(() => { if (onLongPoll()) scheduleProbe() })

// After sleep or a change of network a connection can look open and be dead
// until its next heartbeat fails, up to a minute later. When the page is
// shown again, the network returns, or the clock shows this machine slept,
// ask the server for a sign of life and reconnect if none comes. What was
// missed is sent on reconnecting.
const WAKE_ANSWER_MS = 4_000
const CLOCK_MS = 10_000
let hiddenAt = null
let waking = false
const wake = () => {
  if (onLongPoll()) {
    probeEvery = PROBE_FIRST_MS
    return scheduleProbe(0)
  }
  if (waking || phxSocket.connectionState() === "connecting") return
  // A page that never connected, or left on purpose, is not brought back.
  if (phxSocket.closeWasClean) return
  const dead = setTimeout(() => {
    waking = false
    if (!phxSocket.closeWasClean && phxSocket.connectionState() !== "connecting") reconnectNow()
  }, WAKE_ANSWER_MS)
  waking = true
  const asked = phxSocket.ping(() => { clearTimeout(dead); waking = false })
  if (!asked) {
    clearTimeout(dead)
    waking = false
    reconnectNow()
  }
}
window.addEventListener("online", wake)
document.addEventListener("visibilitychange", () => {
  if (document.hidden) hiddenAt = Date.now()
  else if (hiddenAt && Date.now() - hiddenAt > RETRY_WEBSOCKET_MS) wake()
})
// Some desktop WebViews tell the page nothing when the machine wakes.
let clock = Date.now()
setInterval(() => {
  const slept = Date.now() - clock > 3 * CLOCK_MS
  clock = Date.now()
  if (slept && !document.hidden) wake()
}, CLOCK_MS)

// Moving through messages by keyboard (message_keys.js).
installMessageKeys()

// connect if there are any LiveViews on the page
liveSocket.connect()
// Notifications and the icon badge in the desktop app; nothing in a browser.
startDesktopNotifications()

// The service worker shows notifications and opens them when tapped
// (priv/service_worker/sw.js). Only where the browser has service workers;
// it caches nothing, so registering it changes no page.
if ("serviceWorker" in navigator) {
  navigator.serviceWorker.register("/sw.js", {scope: "/"}).catch(() => {})
}

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

// The lines below enable quality of life phoenix_live_reload
// development features:
//
//     1. stream server logs to the browser console
//     2. click on elements to jump to their definitions in your code editor
//
if (process.env.NODE_ENV === "development") {
  window.addEventListener("phx:live_reload:attached", ({detail: reloader}) => {
    // Enable server log streaming to client.
    // Disable with reloader.disableServerLogs()
    reloader.enableServerLogs()

    // Open configured PLUG_EDITOR at file:line of the clicked element's HEEx component
    //
    //   * click with "c" key pressed to open at caller location
    //   * click with "d" key pressed to open at function component definition location
    let keyDown
    window.addEventListener("keydown", e => keyDown = e.key)
    window.addEventListener("keyup", _e => keyDown = null)
    window.addEventListener("click", e => {
      if(keyDown === "c"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtCaller(e.target)
      } else if(keyDown === "d"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtDef(e.target)
      }
    }, true)

    window.liveReloader = reloader
  })
}


// When the thread panel closes, focus goes back to the message it came from:
// its thread line, else its "Reply in thread" action. A thread opened from
// elsewhere (Threads, Mentions, a search result, a link) whose message is not
// on the page gives it to the composer, else to the page's main region.
window.addEventListener("phx:thread:closed", e => {
  const id = e.detail.id
  const target = document.getElementById(`thread-link-${id}`) || document.getElementById(`reply-in-thread-${id}`) ||
    document.getElementById("composer-body") || document.getElementById("main")
  if (target) target.focus()
})

// A profile photo that fails to load is removed, so the initials under it
// show. A listener here, not an onerror attribute: the
// Content-Security-Policy allows no inline handler. Load errors do not
// bubble, so it listens while they travel down.
document.addEventListener("error", e => {
  if (e.target instanceof HTMLImageElement && e.target.hasAttribute("data-avatar-photo")) e.target.remove()
}, true)

// Every Copy button copies through `copyText` (#136): the Clipboard API
// first, and when the browser refuses it (no permission, a page not in
// focus, an address that is not secure) `document.execCommand("copy")` on
// the selected text. It resolves true only when one of them worked, and
// never rejects, so a refusal leaves no uncaught error. `field`, when
// given, is the read-only field holding the text: it is the one selected
// for the fallback, and it stays selected when neither worked, so the
// person can copy it by hand.
const COPY_BY_HAND = "Press Ctrl+C or Cmd+C to copy."

const copyText = async (text, field) => {
  if (navigator.clipboard?.writeText) {
    try {
      await navigator.clipboard.writeText(text)
      return true
    } catch (_error) {
      // Refused: try the fallback.
    }
  }
  let ok = false
  const target = field || document.createElement("textarea")
  if (!field) {
    target.value = text
    target.setAttribute("readonly", "")
    target.style.position = "fixed"
    target.style.opacity = "0"
    document.body.appendChild(target)
  }
  target.focus({preventScroll: true})
  target.select()
  try { ok = document.execCommand("copy") === true } catch (_error) { ok = false }
  if (!field) target.remove()
  return ok
}

// Announces a sentence in the polite status region, for screen readers.
const announce = text => {
  const status = document.getElementById("clipboard-status")
  if (!status) return
  status.textContent = ""
  requestAnimationFrame(() => { status.textContent = text })
}

// Copies a read-only field (a token, an invite link, the Connect panel's
// command): `JS.dispatch("techat:copy", to: field, detail: %{note: id})`.
// The note, the element with that id, says "Copied." when the text is on
// the clipboard, and otherwise asks for Ctrl+C or Cmd+C with the field
// still selected.
window.addEventListener("techat:copy", async e => {
  const field = e.target
  if (!(field instanceof HTMLInputElement || field instanceof HTMLTextAreaElement)) return
  const note = e.detail?.note ? document.getElementById(e.detail.note) : null
  const ok = await copyText(field.value, field)
  if (!ok) {
    field.focus({preventScroll: true})
    field.select()
  }
  if (!note) return
  note.textContent = ok ? "Copied." : COPY_BY_HAND
  note.dataset.copied = ok ? "true" : "false"
  note.classList.toggle("text-success", ok)
  note.classList.toggle("text-base-content", !ok)
  note.classList.remove("hidden")
})

const copyTimers = new WeakMap()

// Handles one-click Copy on rendered code blocks and Copy link in message actions.
document.addEventListener("click", async e => {
  if (!(e.target instanceof Element)) return

  const codeBtn = e.target.closest(".code-copy-btn")
  if (codeBtn) {
    const code = codeBtn.closest(".code-block")?.querySelector("pre code")
    if (!code) return
    const ok = await copyText(code.textContent ?? "")
    clearTimeout(copyTimers.get(codeBtn))
    codeBtn.dataset.copied = ok ? "true" : "false"
    if (ok) {
      codeBtn.textContent = "Copied"
      codeBtn.setAttribute("aria-label", "Copied")
      announce("Code copied")
    } else {
      // The code itself is selected, for copying by hand.
      window.getSelection()?.selectAllChildren(code)
      codeBtn.textContent = COPY_BY_HAND
      codeBtn.setAttribute("aria-label", COPY_BY_HAND)
      announce(COPY_BY_HAND)
    }
    copyTimers.set(codeBtn, setTimeout(() => {
      if (!codeBtn.isConnected) return
      delete codeBtn.dataset.copied
      codeBtn.textContent = "Copy"
      codeBtn.setAttribute("aria-label", "Copy code")
    }, ok ? 1500 : 4000))
    return
  }

  const linkBtn = e.target.closest("[data-copy-link]")
  if (linkBtn) {
    const path = linkBtn.getAttribute("data-copy-link")
    if (!path) return
    const url = new URL(path, window.location.origin).href
    const ok = await copyText(url)
    clearTimeout(copyTimers.get(linkBtn))
    if (!linkBtn.dataset.origHtml) {
      linkBtn.dataset.origHtml = linkBtn.innerHTML
      linkBtn.dataset.wasSquare = String(linkBtn.classList.contains("btn-square"))
    }
    // A link has no field to leave selected: when the browser refuses, the
    // button says so rather than claim it worked.
    const said = ok ? "Copied" : "Not copied"
    linkBtn.dataset.copied = ok ? "true" : "false"
    linkBtn.classList.remove("btn-square")
    linkBtn.classList.add("px-2", ok ? "text-primary" : "text-base-content")
    linkBtn.textContent = said
    linkBtn.setAttribute("aria-label", said)
    linkBtn.setAttribute("title", ok ? said : "The browser did not allow copying")
    announce(ok ? "Link copied" : "The link was not copied: the browser did not allow it.")
    copyTimers.set(linkBtn, setTimeout(() => {
      if (!linkBtn.isConnected) return
      delete linkBtn.dataset.copied
      if (linkBtn.dataset.origHtml) linkBtn.innerHTML = linkBtn.dataset.origHtml
      if (linkBtn.dataset.wasSquare === "true") linkBtn.classList.add("btn-square")
      linkBtn.classList.remove("px-2", "text-primary", "text-base-content")
      linkBtn.setAttribute("aria-label", "Copy link")
      linkBtn.setAttribute("title", "Copy link")
    }, 1500))
  }
})

// The "techat was updated" bar's Reload.
window.addEventListener("techat:reload", () => window.location.reload())

// Signing out on purpose leaves no unsent drafts on a shared computer.
// The link's own DELETE is sent at once, in the click, and never waits on
// anything: the server removes the push device this session turned on as
// the session ends. Dropping this browser's push subscription is only a
// courtesy, started after the form is on its way and never awaited, and
// only where notifications were allowed (so there can be a subscription):
// in WebKit `pushManager.getSubscription()` can stop the page answering
// (#149), so nothing on the way out may depend on it.
document.addEventListener("click", e => {
  const link = e.target instanceof Element && e.target.closest("#sign-out")
  if (!link || e.defaultPrevented) return
  e.preventDefault()
  e.stopPropagation()
  try {
    Object.keys(localStorage).filter(k => k.startsWith("techat:draft:")).forEach(k => localStorage.removeItem(k))
  } catch (_error) {}
  signOut(link)
}, true)

function dropPushSubscription() {
  try {
    if (!("serviceWorker" in navigator) || !("Notification" in window)) return
    if (Notification.permission !== "granted") return
    navigator.serviceWorker.getRegistration("/")
      .then(registration => registration?.pushManager?.getSubscription())
      .then(subscription => subscription?.unsubscribe())
      .catch(() => {})
  } catch (_error) {}
}

let signingOut = false
function signOut(link) {
  if (signingOut) return
  signingOut = true
  // The server closes this page's socket as the session ends; the reload
  // that would follow must not cut off the sign-out's own navigation.
  checkingSession = true
  const form = document.createElement("form")
  form.method = "post"
  form.action = link.getAttribute("data-to") || link.getAttribute("href")
  form.style.display = "none"
  for (const [name, value] of [["_method", "delete"], ["_csrf_token", link.getAttribute("data-csrf") || ""]]) {
    const input = document.createElement("input")
    input.type = "hidden"
    input.name = name
    input.value = value
    form.appendChild(input)
  }
  document.body.appendChild(form)
  form.submit()
  dropPushSubscription()
}

// What covers the page below 1024px keeps Tab inside it: the sidebar drawer,
// else the thread panel. A dialog or an open menu keeps its own.
const FOCUSABLE = "a[href], button, input, select, textarea, summary, [tabindex]"
const covering = () => {
  if (document.querySelector("dialog[open]")) return null
  const backdrop = document.getElementById("sidebar-backdrop")
  if (backdrop?.checkVisibility()) return document.getElementById("sidebar")
  const panel = document.getElementById("thread-panel")
  return panel && getComputedStyle(panel).position === "fixed" ? panel : null
}
const stopsIn = box => Array.from(box.querySelectorAll(FOCUSABLE))
  .filter(el => el.tabIndex >= 0 && !el.disabled && el.checkVisibility())
window.addEventListener("keydown", e => {
  if (e.key !== "Tab" || e.defaultPrevented) return
  const box = covering()
  if (!box) return
  const stops = stopsIn(box)
  if (stops.length === 0) return
  const at = document.activeElement
  const edge = e.shiftKey ? stops[0] : stops.at(-1)
  // The panel's title takes focus on opening but is no stop: Shift+Tab from it goes round too.
  const before = e.shiftKey && at && !stops.includes(at) &&
    at.compareDocumentPosition(stops[0]) & Node.DOCUMENT_POSITION_FOLLOWING
  if (box.contains(at) && at !== edge && !before) return
  e.preventDefault()
  const to = e.shiftKey ? stops.at(-1) : stops[0]
  to.focus()
})
// Safari and the desktop app skip links on Tab (unless set otherwise), so
// the reachable edge may not be the last stop above and Tab would leave
// what covers the page: a Tab that takes focus out of it goes round instead.
let tabbing = null
window.addEventListener("keydown", e => { if (e.key === "Tab") tabbing = e.shiftKey ? "back" : "on" }, true)
window.addEventListener("keyup", e => { if (e.key === "Tab") tabbing = null }, true)
// When the box comes first in the page, Shift+Tab takes focus out of the
// page altogether, and nothing gets focusin: focusout notices that.
document.addEventListener("focusout", e => {
  if (!tabbing) return
  const box = covering()
  if (!box || !box.contains(e.target) || (e.relatedTarget instanceof Node && box.contains(e.relatedTarget))) return
  const stops = stopsIn(box)
  const to = tabbing === "back" ? stops.at(-1) : stops[0]
  setTimeout(() => { if (!box.contains(document.activeElement)) to?.focus() })
})

// Closing the sidebar drawer puts focus back on the menu button. Escape
// sends this too while the drawer is closed: then focus stays.
window.addEventListener("techat:menu-closed", e => {
  if (e.target.getAttribute("aria-expanded") === "true") e.target.focus()
})

// A window made wide enough for the sidebar to stand beside the page closes
// the drawer, so that it is not found open when the window narrows again.
window.matchMedia("(width >= 64rem)").addEventListener("change", e => {
  const sidebar = document.getElementById("sidebar")
  const open = document.getElementById("sidebar-open")?.getAttribute("aria-expanded") === "true"
  if (e.matches && sidebar && open) liveSocket.execJS(sidebar, sidebar.getAttribute("phx-window-keydown"))
})

// A file dropped outside a drop target does nothing: the browser's own
// answer is to leave techat and open the file.
for (const evt of ["dragover", "drop"]) {
  window.addEventListener(evt, e => {
    if (!hasFiles(e) || dropTarget(e) || e.target.closest?.("input[type=file]")) return
    e.preventDefault()
    e.dataTransfer.dropEffect = "none"
  })
}

// Highlights a LiveView drop target while files are dragged over it.
const dragDepth = new WeakMap()
const dropTarget = e => e.target instanceof Element && e.target.closest("[phx-drop-target]")
const hasFiles = e => Array.from(e.dataTransfer?.types || []).includes("Files")
document.addEventListener("dragenter", e => {
  const el = dropTarget(e)
  if (!el || !hasFiles(e)) return
  const count = (dragDepth.get(el) || 0) + 1
  dragDepth.set(el, count)
  el.classList.add("phx-drop-target-active")
})
document.addEventListener("dragleave", e => {
  const el = dropTarget(e)
  if (!el) return
  const count = Math.max(0, (dragDepth.get(el) || 0) - 1)
  dragDepth.set(el, count)
  if (count === 0) el.classList.remove("phx-drop-target-active")
})
for (const evt of ["drop", "dragend"]) {
  document.addEventListener(evt, () => {
    document.querySelectorAll(".phx-drop-target-active").forEach(el => {
      dragDepth.set(el, 0)
      el.classList.remove("phx-drop-target-active")
    })
  })
}

// Styled confirmation dialog replacing native window.confirm() for any control
// with `data-confirm`. Keeps `data-confirm` on the element for progressive
// enhancement and LiveView tests; on Confirm, sets a one-shot bypass and
// temporarily removes `data-confirm` during the re-triggered click so LiveView
// and phoenix_html proceed without invoking window.confirm().
let confirmPending = null
let confirmBypass = null

document.addEventListener("click", e => {
  const trigger = e.target instanceof Element ? e.target.closest("[data-confirm]") : null
  if (!trigger || trigger === confirmBypass) return

  const dialog = document.getElementById("confirm-dialog")
  const messageEl = document.getElementById("confirm-dialog-message")
  const message = trigger.getAttribute("data-confirm")
  if (!dialog || !messageEl || !message || typeof dialog.showModal !== "function") return

  e.preventDefault()
  e.stopImmediatePropagation()

  confirmPending = trigger
  messageEl.textContent = message
  dialog.addEventListener("close", () => {
    if (confirmPending) {
      const toFocus = confirmPending
      confirmPending = null
      if (toFocus.isConnected) toFocus.focus()
    }
  }, {once: true})
  dialog.showModal()
}, true)

document.addEventListener("click", e => {
  if (!(e.target instanceof Element)) return
  const dialog = document.getElementById("confirm-dialog")
  if (!dialog?.open) return

  if (e.target.closest("#confirm-dialog-cancel")) {
    dialog.close("cancel")
    return
  }

  if (e.target.closest("#confirm-dialog-confirm")) {
    const trigger = confirmPending
    confirmPending = null
    dialog.close("confirm")
    if (trigger && trigger.isConnected) {
      const msg = trigger.getAttribute("data-confirm")
      confirmBypass = trigger
      trigger.removeAttribute("data-confirm")
      try {
        trigger.click()
      } finally {
        if (msg !== null && trigger.isConnected) trigger.setAttribute("data-confirm", msg)
        confirmBypass = null
      }
    }
  }
})

window.addEventListener("keydown", e => {
  if (e.key !== "Escape") return
  const dialog = document.getElementById("confirm-dialog")
  if (!dialog?.open) return
  e.preventDefault()
  e.stopImmediatePropagation()
  dialog.close("cancel")
}, true)
