defmodule TechatWeb.QuickSwitcherComponents do
  @moduledoc """
  The quick switcher (`docs/DESIGN.md` section 6, "Quick switcher"): a
  dialog that lists the member's rooms and direct messages, the same ones
  the sidebar lists (so only what they belong to, checked by `Techat.Chat`),
  with their unread counts. Typing filters it in the browser; Up and Down
  move, Enter opens, Escape closes and gives focus back. Cmd+K on a Mac and
  Ctrl+K elsewhere open it from anywhere, a text field included; the
  sidebar's "Jump to…" button opens it too.
  """
  use Phoenix.Component
  use TechatWeb, :verified_routes

  import TechatWeb.CoreComponents, only: [icon: 1]
  import TechatWeb.SidebarComponents, only: [unread_badge: 1]

  alias Phoenix.LiveView.JS
  alias Techat.Chat.Room

  @doc "The sidebar's button that opens the switcher, with its shortcut."
  def trigger(assigns) do
    ~H"""
    <button
      id="quick-switcher-open"
      type="button"
      class="flex w-full items-center gap-2 rounded-md px-2.5 py-1.5 text-body text-ink-muted hover:bg-base-300 hover:text-base-content"
      phx-click={JS.dispatch("techat:quick-switcher")}
      aria-haspopup="dialog"
      aria-controls="quick-switcher"
      aria-keyshortcuts="Control+K Meta+K"
    >
      <.icon name="hero-arrows-right-left-micro" class="size-4 shrink-0" />
      <span class="min-w-0 flex-1 truncate text-left">Jump to…</span>
      <kbd
        aria-hidden="true"
        class="rounded-sm border border-line bg-base-200 px-1.5 py-0.5 font-mono text-meta leading-none text-ink-muted [[data-platform=mac]_&]:hidden"
      >
        Ctrl K
      </kbd>
      <kbd
        aria-hidden="true"
        class="hidden rounded-sm border border-line bg-base-200 px-1.5 py-0.5 font-mono text-meta leading-none text-ink-muted [[data-platform=mac]_&]:inline"
      >
        ⌘K
      </kbd>
    </button>
    """
  end

  attr :rooms, :list, required: true, doc: "the member's rooms, as the sidebar has them"
  attr :direct, :list, required: true, doc: "the member's direct messages"
  attr :counts, :map, required: true, doc: "unread counts by room id"
  attr :viewer_id, :integer, required: true
  attr :current_room_id, :integer, default: nil

  @doc "The dialog itself. Rendered once per signed-in page, closed."
  def quick_switcher(assigns) do
    assigns =
      assign(assigns,
        items:
          Enum.map(assigns.rooms, &item(&1, &1.name, :room)) ++
            Enum.map(assigns.direct, &item(&1, Room.label(&1, assigns.viewer_id), :direct))
      )

    ~H"""
    <dialog
      id="quick-switcher"
      class="modal modal-top sm:modal-middle"
      aria-labelledby="quick-switcher-title"
      phx-hook=".QuickSwitcher"
      phx-mounted={JS.ignore_attributes(["open"])}
    >
      <div class="modal-box mx-auto mt-[10vh] w-full max-w-md rounded-xl border border-line bg-base-100 p-0 shadow-lg sm:mt-0">
        <h2 id="quick-switcher-title" class="sr-only">Jump to a room or direct message</h2>
        <div class="flex items-center gap-2 rounded-t-xl border-b border-line px-3 transition-[border-color,box-shadow] duration-150 focus-within:border-primary focus-within:ring-2 focus-within:ring-inset focus-within:ring-primary/15">
          <.icon name="hero-magnifying-glass" class="size-4 shrink-0 text-ink-muted" />
          <input
            id="quick-switcher-q"
            type="text"
            role="combobox"
            aria-expanded="true"
            aria-controls="quick-switcher-list"
            aria-autocomplete="list"
            aria-label="Room or person"
            placeholder="Jump to a room or direct message"
            autocomplete="off"
            spellcheck="false"
            class="field-in-ring min-w-0 flex-1 border-0 bg-transparent py-3 text-body outline-none focus-visible:outline-none"
          />
        </div>
        <div
          id="quick-switcher-list"
          role="listbox"
          aria-label="Rooms and direct messages"
          class="max-h-80 overflow-y-auto p-1"
        >
          <.link
            :for={item <- @items}
            id={"switch-#{item.room.id}"}
            navigate={~p"/rooms/#{item.room.slug}"}
            role="option"
            tabindex="-1"
            aria-selected="false"
            data-name={String.downcase(item.label)}
            data-kind={item.kind}
            class="flex items-center gap-2 rounded-md px-2 py-1.5 text-body text-base-content hover:bg-base-200 aria-selected:bg-base-300"
          >
            <span class="inline-flex size-4 shrink-0 items-center justify-center text-ink-muted">
              <%= cond do %>
                <% item.kind == :direct -> %>
                  <.icon name="hero-user-micro" class="size-4" />
                  <span class="sr-only">Direct message:</span>
                <% item.room.kind == "private" -> %>
                  <.icon name="hero-lock-closed-micro" class="size-4" />
                  <span class="sr-only">Private room:</span>
                <% true -> %>
                  <span aria-hidden="true">#</span>
              <% end %>
            </span>
            <span class={[
              "min-w-0 flex-1 truncate",
              Map.has_key?(@counts, item.room.id) && "font-semibold"
            ]}>
              {item.label}
            </span>
            <span
              :if={item.room.id == @current_room_id}
              class="text-meta font-medium text-ink-muted"
            >
              here
            </span>
            <.unread_badge
              count={get_in(@counts, [item.room.id, :messages]) || 0}
              mentions={get_in(@counts, [item.room.id, :mentions]) || 0}
            />
          </.link>
        </div>
        <p
          id="quick-switcher-empty"
          class="px-4 py-3 text-body text-ink-muted"
          hidden={@items != []}
          role="status"
        >
          {if @items == [], do: "You are in no rooms yet.", else: "Nothing matches."}
        </p>
        <p class="flex gap-3 border-t border-line px-3 py-2 text-meta font-medium text-ink-muted [@media(hover:none)]:hidden">
          <span>↑ ↓ to move</span><span>Enter to open</span><span>Esc to close</span>
        </p>
      </div>
      <form method="dialog" class="modal-backdrop">
        <button type="submit" tabindex="-1">Close</button>
      </form>
    </dialog>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".QuickSwitcher">
      // Cmd+K (Mac) or Ctrl+K opens the dialog from anywhere, even a text
      // field, unless another dialog is open. The list filters by name as
      // you type; Up and Down move, Enter follows the chosen link (a live
      // navigation), Escape closes and focus goes back where it was. Changes
      // go through `this.js()`, so the server's patches keep them.
      const mac = /Mac|iPhone|iPad/.test(navigator.platform || navigator.userAgent)
      export default {
        mounted() {
          document.documentElement.dataset.platform = mac ? "mac" : "other"
          this.input = this.el.querySelector("#quick-switcher-q")
          this.onShortcut = e => {
            if (e.key?.toLowerCase() !== "k" || e.altKey || e.shiftKey) return
            if (!(mac ? e.metaKey && !e.ctrlKey : e.ctrlKey && !e.metaKey)) return
            if (!this.el.open && document.querySelector("dialog[open]")) return
            e.preventDefault()
            this.el.open ? this.close() : this.open()
          }
          this.onOpen = () => this.open()
          this.onInput = () => this.filter()
          this.onKey = e => this.key(e)
          this.onClose = () => {
            const back = this.returnTo
            this.returnTo = null
            if (back && document.contains(back)) back.focus()
          }
          window.addEventListener("keydown", this.onShortcut, true)
          window.addEventListener("techat:quick-switcher", this.onOpen)
          this.input.addEventListener("input", this.onInput)
          this.input.addEventListener("keydown", this.onKey)
          this.el.addEventListener("close", this.onClose)
          // A click on a room closes the dialog; the link then navigates.
          this.el.addEventListener("click", e => {
            if (!e.target.closest?.("[role=option]")) return
            this.returnTo = null
            this.close()
          })
        },
        updated() { if (this.el.open) this.filter(true) },
        destroyed() {
          window.removeEventListener("keydown", this.onShortcut, true)
          window.removeEventListener("techat:quick-switcher", this.onOpen)
        },
        options() { return Array.from(this.el.querySelectorAll("[role=option]")) },
        visible() { return this.options().filter(o => !o.hidden) },
        open() {
          if (this.el.open) return
          this.returnTo = document.activeElement
          this.input.value = ""
          this.filter()
          this.el.showModal()
          this.input.focus()
        },
        close() { if (this.el.open) this.el.close() },
        // Shows the rooms whose name holds the text. Keeps the chosen one
        // when it still shows (`keep`), else chooses the first.
        filter(keep = false) {
          const q = this.input.value.trim().toLowerCase()
          this.options().forEach(o => {
            const show = q === "" || o.dataset.name.includes(q)
            if (show) this.js().removeAttribute(o, "hidden")
            else this.js().setAttribute(o, "hidden", "")
          })
          const shown = this.visible()
          const empty = this.el.querySelector("#quick-switcher-empty")
          if (shown.length === 0) this.js().removeAttribute(empty, "hidden")
          else this.js().setAttribute(empty, "hidden", "")
          const current = this.active && shown.includes(this.active) ? this.active : null
          this.choose(keep && current ? current : shown[0] || null)
        },
        choose(option) {
          this.options().forEach(o => this.js().setAttribute(o, "aria-selected", String(o === option)))
          this.active = option
          if (option) {
            this.js().setAttribute(this.input, "aria-activedescendant", option.id)
            option.scrollIntoView({block: "nearest"})
          } else {
            this.js().removeAttribute(this.input, "aria-activedescendant")
          }
        },
        key(e) {
          const shown = this.visible()
          const at = shown.indexOf(this.active)
          if (e.key === "ArrowDown" || e.key === "ArrowUp") {
            e.preventDefault()
            if (shown.length === 0) return
            const step = e.key === "ArrowDown" ? 1 : -1
            this.choose(shown[(at + step + shown.length) % shown.length])
          } else if (e.key === "Enter" && !e.isComposing) {
            e.preventDefault()
            const option = this.active
            if (!option) return
            this.returnTo = null
            this.close()
            option.click()
          }
        }
      }
    </script>
    """
  end

  defp item(room, label, kind), do: %{room: room, label: label, kind: kind}
end
