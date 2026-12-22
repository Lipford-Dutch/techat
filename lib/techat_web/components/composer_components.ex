defmodule TechatWeb.ComposerComponents do
  @moduledoc """
  The composer at the bottom of a room, on `surface-100` with a `line-strong`
  border. Enter sends, Shift+Enter makes a new line; on a touch screen, which
  has no Shift+Enter, Enter makes a new line and the Send button sends. When
  a send fails the text stays and the reason shows under it. Text not sent
  yet is kept in the browser as the room's or thread's draft (`draft`).
  Typing `@` opens a list of the
  room's members to mention, used with the arrow keys, Enter or Tab, and
  Escape. While someone types, the room hears "typing" at most every two
  seconds. Plug-in points: `<:beside>` puts something beside the box (the
  attach button), `<:above>` something over it (the files chosen to send),
  and `drop_target` names the upload that files dropped on the composer go
  to. "Ask to start" sits beside Send when the text mentions exactly one
  agent of the room and the viewer may ask it to start: it sends the
  message with `intent=start`, which queues a work request.
  """
  use Phoenix.Component

  import TechatWeb.CoreComponents, only: [icon: 1]

  attr :form, :any, required: true
  attr :room_name, :string, required: true
  attr :error, :string, default: nil, doc: "why the last send failed"

  attr :members, :list,
    default: [],
    doc: "who `@` offers: `%{id, name}` maps, with `agent` (the badge text) for an agent"

  attr :search, :boolean, default: false, doc: "ask the server who `@` offers, for a big room"
  attr :drop_target, :string, default: nil, doc: "the ref of the upload dropped files go to"

  attr :startable, :list,
    default: [],
    doc:
      "ids of the agents the viewer may ask to start; \"Ask to start\" shows when the text mentions exactly one of the room's agents and it is one of these"

  attr :draft, :string,
    required: true,
    doc: "the key unsent text is kept under in the browser: the member and the room"

  slot :beside, doc: "controls beside the box"
  slot :above, doc: "something over the box"

  def composer(assigns) do
    ~H"""
    <.form
      for={@form}
      id="composer"
      phx-submit="send"
      phx-drop-target={@drop_target}
      class="relative border-t border-line bg-base-100 px-4 pt-3 pb-4"
    >
      <div id="mention-box" phx-update="ignore" class="absolute inset-x-4 bottom-full z-10"></div>
      {render_slot(@above)}
      <div class="flex items-end gap-2 rounded-md border border-line-strong/80 bg-base-100 p-2 transition-[border-color,box-shadow] duration-150 focus-within:border-primary focus-within:ring-2 focus-within:ring-primary/15">
        {render_slot(@beside)}
        <label for="composer-body" class="sr-only">Message {@room_name}</label>
        <textarea
          id="composer-body"
          name={@form[:body].name}
          rows="1"
          placeholder={"Message #{@room_name}"}
          phx-hook=".Composer"
          data-typing="true"
          data-mention-box="mention-box"
          data-members={JSON.encode!(@members)}
          data-search={to_string(@search)}
          data-startable={JSON.encode!(@startable)}
          data-start-button="composer-start"
          aria-autocomplete="list"
          aria-haspopup="listbox"
          data-draft={@draft}
          enterkeyhint="enter"
          aria-describedby="composer-help composer-error"
          class="field-in-ring max-h-60 min-h-[2.25rem] flex-1 resize-none bg-transparent px-1 py-1.5 text-body outline-none focus-visible:outline-none"
        >{Phoenix.HTML.Form.normalize_value("textarea", @form[:body].value)}</textarea>
        <button
          :if={@startable != []}
          id="composer-start"
          type="submit"
          name="intent"
          value="start"
          class="btn btn-sm whitespace-nowrap border-secondary/30 bg-agent-tint text-secondary hover:border-secondary/50 hover:bg-secondary/15"
          hidden
          phx-mounted={Phoenix.LiveView.JS.ignore_attributes(["hidden"])}
        >
          <.icon name="hero-play" class="size-4" /> Ask to start
        </button>
        <button
          type="submit"
          class="btn btn-primary btn-sm btn-square"
          aria-label="Send"
          data-send
        >
          <.icon name="hero-paper-airplane" class="size-4" />
        </button>
      </div>
      <p id="composer-error" class="mt-1 text-meta font-medium text-error" role="alert">
        {@error}
      </p>
      <p id="composer-help" class="sr-only">
        Enter sends and Shift and Enter makes a new line; on a touch screen, Enter makes a new
        line and the Send button sends. Type @ to mention a member.
      </p>
    </.form>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Composer">
      // Enter sends, Shift+Enter makes a new line, Escape cancels an edit, Up
      // in an empty box edits your last message. On
      // a touch screen Enter makes a new line; Control or Command with Enter
      // sends anywhere. Text not sent yet is kept as a draft (data-draft) in
      // localStorage, so it survives another room, a reload and a reconnect;
      // signing out clears the drafts (app.js).
      // The box grows with its text, and empties only once the server has
      // saved the message, so a failed send keeps what was typed. In the
      // composer, "@" opens a list of members (arrows, Enter or Tab, Escape),
      // and typing tells the room at most once every two seconds.
      const TYPING_EVERY_MS = 2000
      const touchScreen = matchMedia("(hover: none) and (pointer: coarse)")
      const AT_QUERY = /(?:^|[^\p{L}\p{N}_])@([^@\n]{0,40})$/u
      export default {
        mounted() {
          this.resize = () => {
            this.el.style.height = "auto"
            this.el.style.height = this.el.scrollHeight + "px"
          }
          this.readMembers()
          this.matches = []
          this.lastTyping = 0
          this.loadDraft()
          this.el.addEventListener("input", () => {
            this.changed()
            this.typing()
            this.complete()
          })
          // Tapping Send keeps the focus, so a phone's keyboard stays open.
          this.el.form?.querySelector("[data-send]")
            ?.addEventListener("mousedown", e => { if (touchScreen.matches) e.preventDefault() })
          // The list closes a moment after the box loses focus (a click on
          // an option comes first), unless the focus is back by then: a send
          // locks the form, which can take the focus away for an instant, and
          // a list closed under the caret let Enter send a half-typed "@Wil".
          this.el.addEventListener("blur", () => setTimeout(() => {
            if (document.activeElement !== this.el) this.close()
          }, 150))
          // What this send carries, so its answer clears that text only.
          this.el.form?.addEventListener("submit", () => { this.sending = this.el.value })
          this.el.addEventListener("keydown", e => {
            // A key an input method is using (picking a candidate) is its
            // own; Safari says so only with keyCode 229.
            if (e.isComposing || e.keyCode === 229) return
            if (this.matches.length > 0) {
              if (e.key === "ArrowDown" || e.key === "ArrowUp") {
                e.preventDefault()
                const step = e.key === "ArrowDown" ? 1 : -1
                this.active = (this.active + step + this.matches.length) % this.matches.length
                this.render()
                return
              }
              if (e.key === "Enter" || e.key === "Tab") {
                e.preventDefault()
                this.choose(this.active)
                return
              }
              if (e.key === "Escape") {
                e.preventDefault()
                this.close()
                return
              }
            }
            // Up in an empty box edits your last message in view, if there
            // is one (assets/js/message_keys.js); with text, Up moves the caret.
            if (e.key === "ArrowUp" && this.el.value === "" && !this.editBox() &&
                !(e.shiftKey || e.altKey || e.ctrlKey || e.metaKey)) {
              const ask = new CustomEvent("techat:edit-last", {bubbles: true, cancelable: true})
              this.el.dispatchEvent(ask)
              if (ask.defaultPrevented) e.preventDefault()
              return
            }
            const sends = e.ctrlKey || e.metaKey || !(e.shiftKey || touchScreen.matches)
            if (e.key === "Enter" && sends) {
              e.preventDefault()
              const files = this.el.form.querySelector("[data-upload-entry]")
              if (this.el.value.trim() !== "" || files) this.el.form.requestSubmit()
            } else if (e.key === "Escape" && this.el.dataset.cancelEvent) {
              // Cancels the edit only, not the thread panel around it.
              e.stopPropagation()
              this.pushEvent(this.el.dataset.cancelEvent, {id: this.el.dataset.cancelId}).catch(() => {})
            }
          })
          // `id` names the composer that sent: the room's or the thread's.
          // The box empties unless something was typed since the send. The
          // kept draft goes only if it is the text sent: another tab of the
          // same room may hold a draft of its own under the same key.
          this.handleEvent("composer:sent", ({id}) => {
            if (this.el.id !== (id || "composer-body")) return
            const sent = this.sending ?? this.el.value
            this.sending = null
            this.lastTyping = 0
            if (this.el.value === sent) {
              this.el.value = ""
              this.close()
            }
            this.text = this.el.value
            this.resize()
            this.updateStart()
            if (!this.draftKey) return
            try {
              const kept = localStorage.getItem(this.draftKey)
              if (this.text.trim() !== "") localStorage.setItem(this.draftKey, this.text)
              else if (kept === sent) localStorage.removeItem(this.draftKey)
            } catch (_) {}
          })
          this.resize()
          this.updateStart()
        },
        updated() {
          this.readMembers()
          if (this.draftKey !== this.key()) {
            // Another thread in the same panel: its own draft.
            this.el.value = ""
            this.close()
            this.loadDraft()
          } else if (this.draftKey && this.el.value !== this.text) {
            // The server never has newer text than this box (a failed send
            // sends back what was typed), so what is typed stays.
            this.el.value = this.text
          }
          this.resize()
          this.updateStart()
        },
        // The text is now what the box holds: kept as the draft.
        changed() {
          this.text = this.el.value
          this.resize()
          this.updateStart()
          if (!this.draftKey) return
          try {
            if (this.text.trim() === "") localStorage.removeItem(this.draftKey)
            else localStorage.setItem(this.draftKey, this.text)
          } catch (_) {} // storage full or turned off: no draft is kept
        },
        key() { return this.el.dataset.draft ? `techat:draft:${this.el.dataset.draft}` : null },
        // An edit box (data-cancel-event) starts with the message's text, so
        // its kept draft, from before a reconnect, wins over that.
        editBox() { return Boolean(this.el.dataset.cancelEvent) },
        loadDraft() {
          this.draftKey = this.key()
          if (this.draftKey && (this.el.value === "" || this.editBox())) {
            try {
              const kept = localStorage.getItem(this.draftKey)
              if (kept !== null || !this.editBox()) this.el.value = kept || ""
            } catch (_) {}
          }
          this.text = this.el.value
        },
        // An edit that ends while connected (saved or cancelled) drops its
        // draft; one that goes with the connection keeps it for the rejoin.
        destroyed() {
          if (this.editBox() && this.draftKey && this.liveSocket.isConnected()) {
            try { localStorage.removeItem(this.draftKey) } catch (_) {}
          }
        },
        // "Ask to start" shows when the text mentions exactly one of the
        // room's agents and the viewer may ask that one. In a big room the
        // list is not in the page, so it shows whenever the viewer may ask
        // some agent; the server checks either way.
        updateStart() {
          const button = document.getElementById(this.el.dataset.startButton || "")
          if (!button) return
          let startable = []
          try { startable = JSON.parse(this.el.dataset.startable || "[]") } catch (_) {}
          let show = false
          if (this.el.dataset.search === "true") {
            show = startable.length > 0 && /(?:^|[^\p{L}\p{N}_\/])@/u.test(this.el.value)
          } else {
            const text = this.el.value.toLowerCase()
            const mentioned = this.members.filter(m => m.agent && this.mentions(text, m.name.toLowerCase()))
            show = mentioned.length === 1 && startable.includes(mentioned[0].id)
          }
          button.hidden = !show
        },
        mentions(text, name) {
          let from = 0
          while (true) {
            const at = text.indexOf("@" + name, from)
            if (at < 0) return false
            const before = at === 0 ? "" : text[at - 1]
            const after = text.slice(at + 1 + name.length, at + 2 + name.length)
            if (!/[\p{L}\p{N}_\/]/u.test(before) && !/[\p{L}\p{N}_]/u.test(after)) return true
            from = at + 1
          }
        },
        // Each composer has its own list ("mention-box-list", "thread-mention-box-list").
        listId() { return `${this.el.dataset.mentionBox}-list` },
        readMembers() {
          try { this.members = JSON.parse(this.el.dataset.members || "[]") } catch (_) { this.members = [] }
        },
        typing() {
          if (!this.el.dataset.typing || this.el.value.trim() === "") return
          const now = Date.now()
          if (now - this.lastTyping >= TYPING_EVERY_MS) {
            this.lastTyping = now
            // No matter when the connection is down. The thread's box says
            // so to its thread only (data-typing-event).
            this.pushEvent(this.el.dataset.typingEvent || "typing", {}).catch(() => {})
          }
        },
        // The "@name" being typed just before the caret, if any.
        query() {
          const before = this.el.value.slice(0, this.el.selectionStart)
          const m = before.match(AT_QUERY)
          return m ? m[1] : null
        },
        complete() {
          const q = this.query()
          if (q === null) return this.close()
          if (this.el.dataset.search === "true") {
            // A big room: the server answers with up to eight members.
            if (q === "") return this.close()
            this.pushEvent("mention_search", {q}, reply => {
              if (this.query() !== q) return
              this.show((reply && reply.members) || [])
            })
            return
          }
          const lower = q.toLowerCase()
          this.show(this.members.filter(m => m.name.toLowerCase().startsWith(lower)).slice(0, 8))
        },
        show(matches) {
          this.matches = matches
          this.active = 0
          if (this.matches.length === 0) return this.close()
          this.render()
        },
        render() {
          const box = document.getElementById(this.el.dataset.mentionBox || "")
          if (!box) return
          let list = document.getElementById(this.listId())
          if (!list) {
            list = document.createElement("ul")
            list.id = this.listId()
            list.setAttribute("role", "listbox")
            list.setAttribute("aria-label", "Members to mention")
            list.className = "mb-1 max-h-60 overflow-y-auto rounded-xl border border-line bg-base-100 p-1 shadow"
            box.appendChild(list)
          }
          list.replaceChildren(...this.matches.map((member, i) => {
            const li = document.createElement("li")
            li.id = `${this.listId()}-${member.id}`
            li.setAttribute("role", "option")
            li.setAttribute("aria-selected", i === this.active ? "true" : "false")
            li.className = "cursor-pointer rounded-md px-2 py-1 text-body" + (i === this.active ? " bg-base-300" : "")
            li.textContent = member.name
            // An agent carries its compact owner badge so its name is not repeated.
            if (member.agent) {
              const badge = document.createElement("span")
              badge.className = "agent-badge ml-1 inline-flex h-5 items-center whitespace-nowrap rounded-sm bg-agent-tint px-1.5 text-meta font-semibold text-secondary"
              badge.title = member.agent
              const parts = member.agent.split(" · ")
              badge.textContent = parts.length > 1 ? `· ${parts.slice(1).join(" · ")}` : member.agent
              li.appendChild(badge)
              const word = document.createElement("span")
              word.className = "ml-1 text-meta font-medium text-ink-muted"
              word.textContent = "agent"
              li.appendChild(word)
            }
            // A guest carries the role badge, as on their messages.
            if (member.guest) {
              const badge = document.createElement("span")
              badge.className = "role-badge badge badge-sm badge-ghost ml-1"
              badge.dataset.role = "guest"
              badge.textContent = "guest"
              li.appendChild(badge)
            }
            li.addEventListener("mousedown", e => { e.preventDefault(); this.choose(i) })
            return li
          }))
          list.hidden = false
          this.el.setAttribute("aria-controls", this.listId())
          this.el.setAttribute("aria-activedescendant", `${this.listId()}-${this.matches[this.active].id}`)
        },
        choose(i) {
          const member = this.matches[i]
          const q = this.query()
          if (!member || q === null) return this.close()
          const caret = this.el.selectionStart
          const start = caret - q.length - 1
          const insert = `@${member.name} `
          this.el.value = this.el.value.slice(0, start) + insert + this.el.value.slice(caret)
          this.el.selectionStart = this.el.selectionEnd = start + insert.length
          this.close()
          // Setting the value fires no input event: say so here.
          this.changed()
        },
        close() {
          this.matches = []
          const list = document.getElementById(this.listId())
          if (list) list.hidden = true
          this.el.removeAttribute("aria-controls")
          this.el.removeAttribute("aria-activedescendant")
        }
      }
    </script>
    """
  end
end
