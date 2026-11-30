defmodule TechatWeb.Layouts do
  @moduledoc "The page layouts: `app/1` for signed-in pages, `signed_out/1` for the rest."
  use TechatWeb, :html

  # root.html.heex is the HTML skeleton around every page.
  embed_templates "layouts/*"

  @doc """
  The layout for signed-in pages: a sidebar on `surface-200` (mentions,
  rooms, direct messages, the signed-in member, profile, members for the
  owner, the theme toggle, sign out) beside the main area on `surface-100`.
  On a phone the sidebar is a drawer behind a menu button.

      <Layouts.app flash={@flash} current_scope={@current_scope}
        rooms={@sidebar_rooms} sidebar={@sidebar} presence={@presence}>
        <h1>Content</h1>
      </Layouts.app>
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :current_scope, :map, required: true, doc: "the signed-in member's scope"

  attr :rooms, :list,
    default: [],
    doc: "the sidebar's rooms (`TechatWeb.RoomsSidebar` assigns them)"

  attr :threads_unread, :integer,
    default: 0,
    doc: "threads with unread replies, for the sidebar's Threads link"

  attr :sidebar, :map,
    default: %{direct: [], counts: %{}, mentions: 0},
    doc: "direct messages and unread counts (`TechatWeb.RoomsSidebar` assigns them)"

  attr :presence, :map,
    default: %{},
    doc: "who is here, by member id (`TechatWeb.PresenceHook` assigns it)"

  attr :current_room_id, :integer, default: nil, doc: "the room on screen, marked in the sidebar"

  attr :current_page, :atom,
    default: nil,
    doc: "a sidebar page on screen (`:mentions`, `:questions`, `:work`, `:search`)"

  attr :fill, :boolean, default: false, doc: "the page fills the main area itself (a room)"
  slot :inner_block, required: true
  slot :aside, doc: "a panel beside the main area of a `fill` page (the thread panel)"

  def app(assigns) do
    ~H"""
    <.skip_link />
    <div class={["flex", if(@fill, do: "h-dvh", else: "min-h-screen")]}>
      <div
        id="sidebar-backdrop"
        class="fixed inset-0 z-30 hidden bg-base-content/40 lg:hidden"
        phx-click={close_sidebar()}
        aria-hidden="true"
      />
      <nav
        id="sidebar"
        aria-label="Main"
        class="fixed inset-y-0 left-0 z-40 flex w-72 max-w-[85vw] flex-col gap-6 border-r border-line bg-base-200 p-4 max-lg:hidden lg:static lg:w-64"
        phx-window-keydown={close_sidebar()}
        phx-key="Escape"
      >
        <div class="flex items-center justify-between gap-2">
          <.link navigate={~p"/"} class="inline-flex items-center gap-2 text-title font-semibold">
            <.logo_mark class="size-6" /> techat
          </.link>
          <button
            type="button"
            class="btn btn-ghost btn-sm btn-square lg:hidden"
            phx-click={close_sidebar()}
            aria-label="Close the menu"
          >
            <.icon name="hero-x-mark" class="size-5" />
          </button>
        </div>

        <div class="min-h-0 flex-1 space-y-6 overflow-y-auto">
          <ul class="space-y-0.5">
            <li>
              <.mentions_link count={@sidebar.mentions} current={@current_page == :mentions} />
            </li>
            <li>
              <.questions_link
                count={Map.get(@sidebar, :questions, 0)}
                current={@current_page == :questions}
              />
            </li>
            <li>
              <.link
                id="work-link"
                navigate={~p"/work"}
                class={["sidebar-link", @current_page == :work && "bg-base-300 font-semibold"]}
                aria-current={if @current_page == :work, do: "page"}
              >
                <.icon name="hero-play-circle" class="size-5" />
                <span class="min-w-0 flex-1 truncate">Work</span>
              </.link>
            </li>
            <li>
              <.link id="threads-link" navigate={~p"/threads"} class="sidebar-link">
                <.icon name="hero-chat-bubble-left-right" class="size-5" />
                <span class={["min-w-0 flex-1 truncate", @threads_unread > 0 && "font-semibold"]}>
                  Threads
                </span>
                <.unread_badge
                  id="threads-unread"
                  count={@threads_unread}
                  label="with unread replies"
                />
              </.link>
            </li>
            <li>
              <.link
                id="search-link"
                navigate={~p"/search"}
                class={["sidebar-link", @current_page == :search && "bg-base-300 font-semibold"]}
                aria-current={if @current_page == :search, do: "page"}
                aria-keyshortcuts="/"
                phx-hook=".SearchKey"
              >
                <.icon name="hero-document-magnifying-glass" class="size-5" />
                <span class="min-w-0 flex-1 truncate">Search messages</span>
              </.link>
            </li>
          </ul>

          <section aria-labelledby="rooms-heading">
            <%!-- Labels, not headings: the sidebar comes first in the page, and
                  its parts must not come before the page's own h1 when a
                  screen reader lists the headings. The sections are named by them. --%>
            <p id="rooms-heading" class="px-2 text-meta font-medium text-ink-muted">Rooms</p>
            <.room_list rooms={@rooms} current_room_id={@current_room_id} counts={@sidebar.counts}>
              <:badge :let={room}>
                <.unread_badge
                  id={"unread-#{room.id}"}
                  count={get_in(@sidebar.counts, [room.id, :messages]) || 0}
                  mentions={get_in(@sidebar.counts, [room.id, :mentions]) || 0}
                />
              </:badge>
            </.room_list>
            <ul class="mt-2 space-y-0.5">
              <li>
                <.link id="new-room-link" navigate={~p"/rooms/new"} class="sidebar-link">
                  <.icon name="hero-plus" class="size-5" /> New room
                </.link>
              </li>
              <li>
                <.link id="browse-rooms-link" navigate={~p"/rooms"} class="sidebar-link">
                  <.icon name="hero-magnifying-glass" class="size-5" /> Browse rooms
                </.link>
              </li>
            </ul>
          </section>

          <section aria-labelledby="direct-heading">
            <p id="direct-heading" class="px-2 text-meta font-medium text-ink-muted">
              Direct messages
            </p>
            <.direct_list
              direct={@sidebar.direct}
              counts={@sidebar.counts}
              presence={@presence}
              viewer_id={@current_scope.member.id}
              current_room_id={@current_room_id}
            />
          </section>
        </div>

        <section aria-label="Your account" class="space-y-3 border-t border-line pt-4">
          <div id="signed-in-member" class="flex items-center gap-3">
            <.avatar member={@current_scope.member} size="sidebar" decorative />
            <span class="truncate text-author font-semibold">{@current_scope.member.name}</span>
          </div>
          <ul class="space-y-1">
            <li>
              <.link navigate={~p"/profile"} class="sidebar-link">
                <.icon name="hero-user-circle" class="size-5" /> Profile
              </.link>
            </li>
            <li>
              <.link navigate={~p"/agents"} class="sidebar-link">
                <.icon name="hero-cpu-chip" class="size-5" /> Agents
              </.link>
            </li>
            <li>
              <.link
                id="notifications-link"
                navigate={~p"/settings/notifications"}
                class={[
                  "sidebar-link",
                  @current_page == :notifications && "bg-base-300 font-semibold"
                ]}
                aria-current={if @current_page == :notifications, do: "page"}
              >
                <.icon name="hero-bell" class="size-5" /> Notifications
              </.link>
            </li>
            <li :if={@current_scope.member.role == "owner"}>
              <.link navigate={~p"/members"} class="sidebar-link">
                <.icon name="hero-users" class="size-5" /> Members
              </.link>
            </li>
            <li>
              <.link href={~p"/sign-out"} method="delete" class="sidebar-link">
                <.icon name="hero-arrow-right-start-on-rectangle" class="size-5" /> Sign out
              </.link>
            </li>
          </ul>
          <.theme_toggle />
        </section>
      </nav>

      <div class="flex min-w-0 flex-1 flex-col">
        <header class="flex items-center gap-2 border-b border-line bg-base-200 px-4 py-2 lg:hidden">
          <button
            id="sidebar-open"
            type="button"
            class="btn btn-ghost btn-sm btn-square"
            phx-click={open_sidebar()}
            aria-controls="sidebar"
            aria-expanded="false"
            aria-label="Open the menu"
          >
            <.icon name="hero-bars-3" class="size-5" />
          </button>
          <span class="inline-flex items-center gap-2 text-title font-semibold">
            <.logo_mark class="size-6" /> techat
          </span>
        </header>
        <div :if={@fill} class="flex min-h-0 flex-1">
          <main id="main" tabindex="-1" class="flex min-w-0 flex-1 flex-col bg-base-100">
            {render_slot(@inner_block)}
          </main>
          {render_slot(@aside)}
        </div>
        <main :if={!@fill} id="main" tabindex="-1" class="flex-1 bg-base-100 px-4 py-6 sm:px-6">
          <div class="mx-auto max-w-3xl space-y-6">
            {render_slot(@inner_block)}
          </div>
        </main>
      </div>
    </div>

    <.flash_group flash={@flash} />
    <div id="activity" phx-hook=".Activity" hidden></div>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Activity">
      // Says "away" after five minutes with no activity in this window, and
      // "back" on the next key, pointer or focus. The server counts a member
      // away only when every one of their windows is.
      const AWAY_AFTER_MS = 5 * 60 * 1000
      export default {
        mounted() {
          this.away = false
          this.last = Date.now()
          this.onActivity = () => {
            this.last = Date.now()
            if (this.away) { this.away = false; this.pushEvent("presence", {away: false}) }
          }
          this.events = ["keydown", "pointerdown", "pointermove", "wheel", "focus", "touchstart"]
          this.events.forEach(e => window.addEventListener(e, this.onActivity, {passive: true}))
          this.timer = setInterval(() => {
            if (!this.away && Date.now() - this.last >= AWAY_AFTER_MS) {
              this.away = true
              this.pushEvent("presence", {away: true})
            }
          }, 30 * 1000)
        },
        reconnected() { if (this.away) this.pushEvent("presence", {away: true}) },
        destroyed() {
          clearInterval(this.timer)
          this.events.forEach(e => window.removeEventListener(e, this.onActivity))
        }
      }
    </script>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".SearchKey">
      // The / key opens search, or focuses its box when already there, unless
      // a field has focus (then it types a slash).
      export default {
        mounted() {
          this.onKey = event => {
            const target = event.target
            const typing = target instanceof HTMLElement &&
              (target.isContentEditable || ["INPUT", "TEXTAREA", "SELECT"].includes(target.tagName))
            if (event.key !== "/" || typing || event.ctrlKey || event.metaKey || event.altKey) return
            event.preventDefault()
            const box = document.getElementById("search-q")
            if (box) box.focus(); else this.el.click()
          }
          window.addEventListener("keydown", this.onKey)
        },
        destroyed() { window.removeEventListener("keydown", this.onKey) }
      }
    </script>
    """
  end

  defp open_sidebar do
    JS.remove_class("max-lg:hidden", to: "#sidebar")
    |> JS.remove_class("hidden", to: "#sidebar-backdrop")
    |> JS.set_attribute({"aria-expanded", "true"}, to: "#sidebar-open")
    |> JS.focus_first(to: "#sidebar")
  end

  defp close_sidebar do
    JS.add_class("max-lg:hidden", to: "#sidebar")
    |> JS.add_class("hidden", to: "#sidebar-backdrop")
    |> JS.set_attribute({"aria-expanded", "false"}, to: "#sidebar-open")
  end

  @doc """
  The layout for signed-out pages (setup, sign in, invite, password reset):
  no sidebar, a centred column and the page title in the `display` style.
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :title, :string, required: true, doc: "the page heading"
  slot :subtitle
  slot :inner_block, required: true

  def signed_out(assigns) do
    ~H"""
    <.skip_link />
    <header class="flex items-center justify-between gap-4 px-4 py-3 sm:px-6">
      <.logo />
      <.theme_toggle />
    </header>
    <main id="main" tabindex="-1" class="px-4 pt-6 pb-12 sm:px-6">
      <div class="mx-auto max-w-sm space-y-6">
        <div class="space-y-2">
          <h1 class="text-display font-semibold">{@title}</h1>
          <p :if={@subtitle != []} class="text-body text-ink-muted">{render_slot(@subtitle)}</p>
        </div>
        {render_slot(@inner_block)}
      </div>
    </main>

    <.flash_group flash={@flash} />
    """
  end

  defp skip_link(assigns) do
    ~H"""
    <a
      href="#main"
      class="sr-only focus:not-sr-only focus:fixed focus:left-4 focus:top-4 focus:z-50 focus:rounded-md focus:bg-base-100 focus:px-4 focus:py-2"
    >
      Skip to content
    </a>
    """
  end

  @doc """
  The techat mark: two speech shapes, the agent's behind the person's. Drawn
  inline so its colors come from the theme (`secondary` behind, `primary` in
  front) and one drawing serves light and dark. Decorative: the wordmark
  beside it carries the name.
  """
  attr :class, :string, default: "size-6"

  def logo_mark(assigns) do
    ~H"""
    <svg viewBox="0 0 32 32" class={["flex-none", @class]} aria-hidden="true" focusable="false">
      <path
        class="fill-secondary"
        d="M14 3H24A5 5 0 0 1 29 8V13A5 5 0 0 1 26.5 17.3V16A7.5 7.5 0 0 0 19 8.5H9.2A5 5 0 0 1 14 3Z"
      />
      <path
        class="fill-primary"
        d="M8 11H19A5 5 0 0 1 24 16V21A5 5 0 0 1 19 26H10L4.6 29.4A.6.6 0 0 1 3.7 28.8L4.2 24.6A5 5 0 0 1 3 21V16A5 5 0 0 1 8 11Z"
      />
    </svg>
    """
  end

  @doc """
  The full logo, mark and wordmark, for signed-out pages. Two files, one per
  theme, because the wordmark is drawn as outlines in the ink color.
  """
  def logo(assigns) do
    ~H"""
    <span class="inline-flex">
      <img src={~p"/images/techat-logo.svg"} alt="techat" width="127" height="32" class="dark:hidden" />
      <img
        src={~p"/images/techat-logo-on-dark.svg"}
        alt="techat"
        width="127"
        height="32"
        class="hidden dark:block"
      />
    </span>
    """
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title="Connection lost"
        phx-disconnected={
          show(".phx-client-error #client-error")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        Trying to reconnect. If this lasts, check your connection.
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
        <%!-- The expected address in parts, so no page holds an absolute URL;
              app.js puts it together when the hint shows. --%>
        <span
          id="origin-hint"
          class="block mt-1"
          data-scheme={TechatWeb.Endpoint.struct_url().scheme}
          data-host={TechatWeb.Origins.public_host()}
          data-port={TechatWeb.Endpoint.struct_url().port}
          hidden
        >
          This page may have been opened at an address this install does not expect.
          Open it at <a id="origin-hint-link" class="link" href="/"></a>.
        </span>
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title="Something went wrong on the server"
        phx-disconnected={
          show(".phx-server-error #server-error")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        Trying to reconnect. If this lasts, reload the page.
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc """
  Provides dark vs light theme toggle based on themes defined in app.css.

  See <head> in root.html.heex which applies the theme before page load.
  """
  def theme_toggle(assigns) do
    ~H"""
    <div class="card relative flex flex-row items-center border-2 border-base-300 bg-base-300 rounded-full">
      <div class="absolute w-1/3 h-full rounded-full border-1 border-base-200 bg-base-100 brightness-200 left-0 [[data-theme=light]_&]:left-1/3 [[data-theme=dark]_&]:left-2/3 [[data-theme-source=system]_&]:!left-0 transition-[left]" />

      <button
        class="flex p-2 cursor-pointer w-1/3 rounded-full"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="system"
        aria-label="Use the system theme"
      >
        <.icon name="hero-computer-desktop-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3 rounded-full"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
        aria-label="Use the light theme"
      >
        <.icon name="hero-sun-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3 rounded-full"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
        aria-label="Use the dark theme"
      >
        <.icon name="hero-moon-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>
    </div>
    """
  end
end
