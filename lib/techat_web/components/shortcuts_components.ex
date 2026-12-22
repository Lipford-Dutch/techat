defmodule TechatWeb.ShortcutsComponents do
  @moduledoc """
  The keyboard shortcuts list (`docs/DESIGN.md`, "Keyboard"). `?`, when
  focus is not in a text field, or "Keyboard shortcuts" in the account menu
  opens a modal `<dialog>` styled as the confirm dialog, every shortcut the
  app has by group. Escape or Close closes it and focus goes back where it
  was.

  `groups/0` is the one list: the dialog renders it and
  `docs/guide/keyboard.md` carries `markdown/0` of it word for word (a test
  holds them together).
  """
  use Phoenix.Component

  alias Phoenix.LiveView.JS

  @groups [
    {"Anywhere",
     [
       {["/"], "Search"},
       {["Ctrl+K", "Cmd+K"], "Jump to a room or direct message"},
       {["?"], "This list of shortcuts"}
     ]},
    {"In a room or a thread",
     [
       {["Tab"], "Reach the messages: one stop for the whole list"},
       {["Up", "Down"], "Move to the message before or after"},
       {["Home", "End"],
        "Move to the first message loaded or the newest (Fn+Left or Fn+Right on a Mac without them)"},
       {["Tab"],
        "On a message: its links and buttons, then on to the composer (links need Option+Tab in Safari and the desktop app)"},
       {["Escape"], "Back to the composer; in a thread's composer, close the thread"},
       {["R"], "Reply in the message's thread"},
       {["E"], "Edit the message, when it is yours"},
       {["P"], "Pin or unpin the message, when you may"},
       {["Enter"], "Open the message's thread"},
       {["Up"], "In an empty composer: edit your last message in view"}
     ]},
    {"In the composer",
     [
       {["Enter"], "Send"},
       {["Shift+Enter"], "New line"},
       {["Ctrl+Enter", "Cmd+Enter"], "Send, on a touch screen too"},
       {["@"], "Mention someone: Up and Down choose, Enter or Tab picks, Escape closes"},
       {["Escape"], "In an edit box: cancel the edit"}
     ]}
  ]

  @doc "Every shortcut, by group: `{group, [{keys, what it does}]}`, keys being alternatives."
  def groups, do: @groups

  @doc "The groups as the Markdown tables `docs/guide/keyboard.md` carries."
  def markdown do
    Enum.map_join(@groups, "\n", fn {group, rows} ->
      lines =
        Enum.map(rows, fn {keys, action} ->
          "| #{Enum.map_join(keys, " or ", &"<kbd>#{&1}</kbd>")} | #{action} |"
        end)

      Enum.join(["## #{group}", "", "| Keys | What it does |", "| --- | --- |" | lines], "\n") <>
        "\n"
    end)
  end

  def shortcuts_dialog(assigns) do
    assigns = assign(assigns, groups: @groups)

    ~H"""
    <dialog
      id="shortcuts-dialog"
      class="modal"
      aria-labelledby="shortcuts-title"
      phx-hook=".Shortcuts"
      phx-mounted={JS.ignore_attributes(["open"])}
    >
      <div class="modal-box max-h-[85vh] w-full max-w-lg overflow-y-auto overscroll-contain rounded-xl border border-line bg-base-100 p-5 shadow-lg">
        <div class="flex items-center justify-between gap-3">
          <h2 id="shortcuts-title" class="text-title font-semibold">Keyboard shortcuts</h2>
          <button
            id="shortcuts-close"
            type="button"
            class="btn btn-ghost btn-sm"
            phx-click={JS.dispatch("techat:close-shortcuts")}
          >
            Close
          </button>
        </div>
        <div :for={{group, rows} <- @groups} class="mt-4">
          <h3 class="text-meta font-semibold text-ink-muted">{group}</h3>
          <dl class="mt-1 divide-y divide-line">
            <div :for={{keys, action} <- rows} class="flex items-baseline gap-3 py-1.5">
              <dt class="w-36 shrink-0 text-meta">
                <%= for {key, i} <- Enum.with_index(keys) do %>
                  <span :if={i > 0} class="text-ink-muted">or</span>
                  <kbd class="rounded-sm border border-line bg-base-200 px-1.5 py-0.5 font-mono text-meta leading-none text-base-content">{key}</kbd>
                <% end %>
              </dt>
              <dd class="text-body">{action}</dd>
            </div>
          </dl>
        </div>
      </div>
      <form method="dialog" class="modal-backdrop">
        <button type="submit" tabindex="-1">Close</button>
      </form>
    </dialog>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Shortcuts">
      // `?` opens the list unless focus is in a text field or a dialog is
      // open; so does a control marked data-open-shortcuts (the account
      // menu's item, whose menu closes first). Escape, Close or the backdrop
      // closes it, and focus goes back to where it was: the menu's own
      // button when the menu opened it.
      const typing = el => el instanceof HTMLElement &&
        (el.isContentEditable || ["INPUT", "TEXTAREA", "SELECT"].includes(el.tagName))
      export default {
        mounted() {
          this.onKey = e => {
            if (e.key !== "?" || e.ctrlKey || e.metaKey || e.altKey || e.defaultPrevented) return
            if (typing(e.target) || document.querySelector("dialog[open]")) return
            e.preventDefault()
            this.open(document.activeElement)
          }
          this.onClick = e => {
            const trigger = e.target instanceof Element && e.target.closest("[data-open-shortcuts]")
            if (!trigger) return
            const menu = trigger.closest("details[open]")
            if (menu) menu.open = false
            this.open(menu?.querySelector("summary") || trigger)
          }
          this.onClose = () => {
            const back = this.returnTo
            this.returnTo = null
            if (back && back.isConnected) back.focus()
          }
          this.close = () => this.el.open && this.el.close()
          window.addEventListener("keydown", this.onKey)
          document.addEventListener("click", this.onClick)
          window.addEventListener("techat:close-shortcuts", this.close)
          this.el.addEventListener("close", this.onClose)
        },
        destroyed() {
          window.removeEventListener("keydown", this.onKey)
          document.removeEventListener("click", this.onClick)
          window.removeEventListener("techat:close-shortcuts", this.close)
        },
        open(from) {
          if (this.el.open) return
          this.returnTo = from && from !== document.body ? from : null
          this.el.showModal()
          this.el.querySelector("#shortcuts-close")?.focus()
        }
      }
    </script>
    """
  end
end
