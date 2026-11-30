defmodule TechatWeb.ComposerComponents do
  @moduledoc """
  The composer at the bottom of a room, on `surface-100` with a `line-strong`
  border. Enter sends, Shift+Enter makes a new line. When a send fails the
  text stays and the reason shows under it. Typing `@` opens a list of the
  room's members to mention, used with the arrow keys, Enter or Tab, and
  Escape. While someone types, the room hears "typing" at most every two
  seconds. Plug-in points: `<:beside>` puts something beside the box (the
  attach button), `<:above>` something over it (the files chosen to send),
  and `drop_target` names the upload that files dropped on the composer go
  to.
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
      <div class="flex items-end gap-2 rounded-md border border-line-strong bg-base-100 p-2 focus-within:border-primary">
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
          aria-autocomplete="list"
          aria-haspopup="listbox"
          aria-expanded="false"
          aria-describedby="composer-help composer-error"
          class="max-h-60 min-h-[2.25rem] flex-1 resize-none bg-transparent px-1 py-1.5 text-body outline-none focus-visible:outline-none"
        >{Phoenix.HTML.Form.normalize_value("textarea", @form[:body].value)}</textarea>
        <button type="submit" class="btn btn-primary btn-sm btn-square" aria-label="Send">
          <.icon name="hero-paper-airplane" class="size-4" />
        </button>
      </div>
      <p id="composer-error" class="mt-1 text-meta font-medium text-error" role="alert">
        {@error}
      </p>
      <p id="composer-help" class="sr-only">
        Enter sends. Shift and Enter makes a new line. Type @ to mention a member.
      </p>
    </.form>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Composer">
      // Enter sends, Shift+Enter makes a new line, Escape cancels an edit.
      // The box grows with its text, and empties only once the server has
      // saved the message, so a failed send keeps what was typed. In the
      // composer, "@" opens a list of members (arrows, Enter or Tab, Escape),
      // and typing tells the room at most once every two seconds.
      const TYPING_EVERY_MS = 2000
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
          this.el.addEventListener("input", () => {
            this.resize()
            this.typing()
            this.complete()
          })
          this.el.addEventListener("blur", () => setTimeout(() => this.close(), 150))
          this.el.addEventListener("keydown", e => {
            if (this.matches.length > 0 && !e.isComposing) {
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
            if (e.key === "Enter" && !e.shiftKey && !e.isComposing) {
              e.preventDefault()
              const files = this.el.form.querySelector("[data-upload-entry]")
              if (this.el.value.trim() !== "" || files) this.el.form.requestSubmit()
            } else if (e.key === "Escape" && this.el.dataset.cancelEvent) {
              // Cancels the edit only, not the thread panel around it.
              e.stopPropagation()
              this.pushEvent(this.el.dataset.cancelEvent, {id: this.el.dataset.cancelId})
            }
          })
          // `id` names the composer that sent: the room's or the thread's.
          this.handleEvent("composer:sent", ({id}) => {
            if (this.el.id !== (id || "composer-body")) return
            this.el.value = ""
            this.lastTyping = 0
            this.close()
            this.resize()
          })
          this.resize()
        },
        updated() { this.readMembers() },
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
            this.pushEvent("typing", {})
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
            // An agent carries its badge, the same text and look as everywhere else.
            if (member.agent) {
              const badge = document.createElement("span")
              badge.className = "agent-badge ml-1 inline-flex h-5 items-center whitespace-nowrap rounded-sm bg-agent-tint px-1.5 text-meta font-semibold text-secondary"
              badge.textContent = member.agent
              li.appendChild(badge)
              const word = document.createElement("span")
              word.className = "ml-1 text-meta font-medium text-ink-muted"
              word.textContent = "agent"
              li.appendChild(word)
            }
            li.addEventListener("mousedown", e => { e.preventDefault(); this.choose(i) })
            return li
          }))
          list.hidden = false
          this.el.setAttribute("aria-controls", this.listId())
          this.el.setAttribute("aria-expanded", "true")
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
          this.resize()
        },
        close() {
          this.matches = []
          const list = document.getElementById(this.listId())
          if (list) list.hidden = true
          this.el.setAttribute("aria-expanded", "false")
          this.el.removeAttribute("aria-activedescendant")
        }
      }
    </script>
    """
  end
end
