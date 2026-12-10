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

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
// Sent each time a LiveView joins: the browser's time zone, so times show in
// the viewer's zone; the newest message the page already holds, so a room
// that reconnects is sent what it missed and nothing twice; whether that is
// the room's newest (not a page of older ones); and whether the window has
// focus, so a room opened in the background is not marked read.
// The Phoenix socket also calls this, with no element, for its own connect
// parameters: then only the CSRF token, which the session needs.
const connectParams = el => {
  if (!el) return {_csrf_token: csrfToken}
  const ids = Array.from(el.querySelectorAll("#messages [data-message-id]"), m => Number(m.dataset.messageId))
  return {
    _csrf_token: csrfToken,
    time_zone: Intl.DateTimeFormat().resolvedOptions().timeZone,
    last_message_id: ids.length > 0 ? Math.max(...ids) : null,
    following: !el.querySelector("#room-not-latest"),
    focused: document.hasFocus() && !document.hidden,
    // The read marker the room page was first shown, so its "New" line
    // stays put after a reconnect.
    last_read_id: el.querySelector("#message-scroller")?.dataset.lastRead ?? null,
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

const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: connectParams,
  hooks: {...colocatedHooks, LiveLog, Popover},
})

// Show progress bar on live navigation and form submits
// The bar takes the theme's brand color, so no color value lives here.
const brand = getComputedStyle(document.documentElement).getPropertyValue("--color-primary").trim()
topbar.config({barColors: {0: brand}, shadowColor: "transparent"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

// When the server closes the socket on purpose (code 1000), LiveView waits
// a random 5 to 10 seconds and reloads, showing "Connection lost" meanwhile.
// The server does that when this session ends (sign-out elsewhere, a new
// password, deactivation): then this page now answers with a redirect, so
// reload at once and the server sends us to sign-in. Anything else (a
// restart, a deploy, no answer) is left to LiveView's own delay.
// A close this page asked for, as on leaving it, is clean and not checked;
// this is registered before connecting so it runs before LiveView's own
// handler, which disconnects (and so marks the close clean) as it starts.
let checkingSession = false
const phxSocket = liveSocket.getSocket()
phxSocket.onClose(async event => {
  if (event?.code !== 1000 || phxSocket.closeWasClean || checkingSession) return
  checkingSession = true
  try {
    const response = await fetch(window.location.href, {redirect: "manual", cache: "no-store"})
    if (response.type === "opaqueredirect") return window.location.reload()
  } catch (_error) {
    // The server is not answering; LiveView's reload will try later.
  }
  checkingSession = false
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

// connect if there are any LiveViews on the page
liveSocket.connect()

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
// its thread line, else its "Reply in thread" action.
window.addEventListener("phx:thread:closed", e => {
  const id = e.detail.id
  const target = document.getElementById(`thread-link-${id}`) || document.getElementById(`reply-in-thread-${id}`)
  if (target) target.focus()
})

// A profile photo that fails to load is removed, so the initials under it
// show. A listener here, not an onerror attribute: the
// Content-Security-Policy allows no inline handler. Load errors do not
// bubble, so it listens while they travel down.
document.addEventListener("error", e => {
  if (e.target instanceof HTMLImageElement && e.target.hasAttribute("data-avatar-photo")) e.target.remove()
}, true)

// Copies a one-time link from a read-only field (the members page).
window.addEventListener("techat:copy", e => {
  const field = e.target
  field.select()
  if (navigator.clipboard) {
    navigator.clipboard.writeText(field.value)
  } else {
    document.execCommand("copy")
  }
})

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
