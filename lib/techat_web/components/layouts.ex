defmodule TechatWeb.Layouts do
  @moduledoc "The page layouts: `app/1` for signed-in pages, `signed_out/1` for the rest."
  use TechatWeb, :html

  # root.html.heex is the HTML skeleton around every page.
  embed_templates "layouts/*"

  # The documentation's address in mkdocs.yml (`site_url`), if it has one:
  # the account menu's Help when TECHAT_HELP_URL is not set.
  @external_resource "mkdocs.yml"
  @docs_site_url (case File.read("mkdocs.yml") do
                    {:ok, text} ->
                      case Regex.run(~r/^site_url:\s*["']?([^"'\s#]+)/m, text) do
                        [_, url] -> url
                        _ -> nil
                      end

                    _ ->
                      nil
                  end)

  @doc """
  Where the account menu's Help goes: TECHAT_HELP_URL, else the `site_url`
  in mkdocs.yml, else nil (no Help item).
  """
  def help_url do
    case Application.get_env(:techat, :help_url) || @docs_site_url do
      url when is_binary(url) and url != "" -> url
      _ -> nil
    end
  end

  @doc "The version the account menu shows: techat's, from VERSION."
  def version, do: Techat.Release.version()

  @doc """
  The layout for signed-in pages: a sidebar on `surface-200` (search, the
  quick switcher's "Jump to…" (`TechatWeb.QuickSwitcherComponents`), mentions,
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

  attr :update_ready, :boolean,
    default: false,
    doc: "a newer techat is running than this page (`TechatWeb.UpdateHook` assigns it)"

  attr :current_room_id, :integer, default: nil, doc: "the room on screen, marked in the sidebar"

  attr :current_agent_id, :integer,
    default: nil,
    doc: "the agent on screen, marked in the sidebar"

  attr :current_page, :atom,
    default: nil,
    doc:
      "a sidebar page on screen (`:mentions`, `:questions`, `:work`, `:threads`, `:search`, `:notifications`, `:tokens`)"

  attr :fill, :boolean, default: false, doc: "the page fills the main area itself (a room)"
  slot :header, doc: "an optional 56px page header bar for non-`fill` pages"
  slot :inner_block, required: true
  slot :aside, doc: "a panel beside the main area of a `fill` page (the thread panel)"

  def app(assigns) do
    assigns = assign(assigns, :unread, Map.get(assigns.sidebar, :total, 0))

    ~H"""
    <.skip_link />
    <span id="app-badge" phx-hook="AppBadge" data-count={@unread} hidden></span>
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
        class="fixed inset-y-0 left-0 z-40 flex w-72 max-w-[85vw] flex-col gap-4 border-r border-line bg-base-200 p-3 max-lg:hidden lg:static lg:w-64"
        phx-window-keydown={close_sidebar()}
        phx-key="Escape"
      >
        <div class="flex items-center justify-between gap-2 px-1">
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

        <.link
          id="search-link"
          navigate={~p"/search"}
          class={[
            "flex items-center gap-2 rounded-md border border-line bg-base-100 px-2.5 py-1.5 text-body text-ink-muted hover:border-line-strong hover:text-base-content",
            @current_page == :search && "border-primary font-semibold text-base-content"
          ]}
          aria-current={if @current_page == :search, do: "page"}
          aria-keyshortcuts="/"
          phx-hook=".SearchKey"
        >
          <.icon name="hero-magnifying-glass" class="size-4 shrink-0" />
          <span class="min-w-0 flex-1 truncate">Search…</span>
          <kbd
            aria-hidden="true"
            class="rounded-sm border border-line bg-base-200 px-1.5 py-0.5 font-mono text-meta leading-none text-ink-muted"
          >
            /
          </kbd>
        </.link>

        <div class="min-h-0 flex-1 space-y-4 overflow-y-auto">
          <TechatWeb.QuickSwitcherComponents.trigger />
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
            <li :if={not Techat.Accounts.Member.guest?(@current_scope.member)}>
              <.link
                id="work-link"
                navigate={~p"/work"}
                class={[
                  "sidebar-link",
                  @current_page == :work && "bg-base-300 font-semibold text-base-content"
                ]}
                aria-current={if @current_page == :work, do: "page"}
              >
                <.icon name="hero-play-circle" class="size-4 shrink-0" />
                <span class="min-w-0 flex-1 truncate">Work</span>
              </.link>
            </li>
            <li>
              <.link
                id="threads-link"
                navigate={~p"/threads"}
                class={[
                  "sidebar-link",
                  @current_page == :threads && "bg-base-300 font-semibold text-base-content"
                ]}
                aria-current={if @current_page == :threads, do: "page"}
              >
                <.icon name="hero-chat-bubble-left-right" class="size-4 shrink-0" />
                <span class={[
                  "min-w-0 flex-1 truncate",
                  @threads_unread > 0 && "font-semibold text-base-content"
                ]}>
                  Threads
                </span>
                <.unread_badge
                  id="threads-unread"
                  count={@threads_unread}
                  label="with unread replies"
                />
              </.link>
            </li>
          </ul>

          <section aria-labelledby="rooms-heading">
            <%!-- Labels, not headings: the sidebar comes first in the page, and
                  its parts must not come before the page's own h1 when a
                  screen reader lists the headings. The sections are named by them. --%>
            <div class="flex items-center justify-between gap-1 px-2">
              <p id="rooms-heading" class="text-meta font-medium text-ink-muted">Rooms</p>
              <div
                :if={not Techat.Accounts.Member.guest?(@current_scope.member)}
                class="flex items-center gap-0.5"
              >
                <.link
                  id="browse-rooms-link"
                  navigate={~p"/rooms"}
                  class="inline-flex size-6 items-center justify-center rounded-md text-ink-muted hover:bg-base-300 hover:text-base-content"
                  aria-label="Browse rooms"
                  title="Browse rooms"
                >
                  <.icon name="hero-squares-2x2-micro" class="size-4" />
                  <span class="sr-only">Browse rooms</span>
                </.link>
                <.link
                  id="new-room-link"
                  navigate={~p"/rooms/new"}
                  class="inline-flex size-6 items-center justify-center rounded-md text-ink-muted hover:bg-base-300 hover:text-base-content"
                  aria-label="New room"
                  title="New room"
                >
                  <.icon name="hero-plus-micro" class="size-4" />
                  <span class="sr-only">New room</span>
                </.link>
              </div>
            </div>
            <.room_list rooms={@rooms} current_room_id={@current_room_id} counts={@sidebar.counts}>
              <:badge :let={room}>
                <.level_indicator level={@sidebar[:levels][room.id]} />
                <.unread_badge
                  id={"unread-#{room.id}"}
                  count={get_in(@sidebar.counts, [room.id, :messages]) || 0}
                  mentions={get_in(@sidebar.counts, [room.id, :mentions]) || 0}
                />
              </:badge>
            </.room_list>
          </section>

          <section aria-labelledby="direct-heading">
            <div class="flex items-center justify-between gap-1 px-2">
              <p id="direct-heading" class="text-meta font-medium text-ink-muted">
                Direct messages
              </p>
              <.link
                id="new-direct-link"
                navigate={~p"/direct/new"}
                class="inline-flex size-6 items-center justify-center rounded-md text-ink-muted hover:bg-base-300 hover:text-base-content"
                aria-label="New direct message"
                title="New direct message"
              >
                <.icon name="hero-plus-micro" class="size-4" />
                <span class="sr-only">New direct message</span>
              </.link>
            </div>
            <.direct_list
              direct={@sidebar.direct}
              levels={@sidebar[:levels] || %{}}
              counts={@sidebar.counts}
              presence={@presence}
              viewer_id={@current_scope.member.id}
              current_room_id={@current_room_id}
            />
          </section>

          <section
            :if={not Techat.Accounts.Member.guest?(@current_scope.member)}
            aria-labelledby="agents-heading"
          >
            <div class="flex items-center justify-between gap-1 px-2">
              <p id="agents-heading" class="text-meta font-medium text-ink-muted">Agents</p>
              <div class="flex items-center gap-0.5">
                <.link
                  id="all-agents-link"
                  navigate={~p"/agents"}
                  class="inline-flex size-6 items-center justify-center rounded-md text-ink-muted hover:bg-base-300 hover:text-base-content"
                  aria-label="All agents"
                  title="All agents"
                >
                  <.icon name="hero-squares-2x2-micro" class="size-4" />
                  <span class="sr-only">All agents</span>
                </.link>
                <.link
                  id="add-agent-link"
                  navigate={~p"/agents?add=1"}
                  class="inline-flex size-6 items-center justify-center rounded-md text-ink-muted hover:bg-base-300 hover:text-base-content"
                  aria-label="Add an agent"
                  title="Add an agent"
                >
                  <.icon name="hero-plus-micro" class="size-4" />
                  <span class="sr-only">Add an agent</span>
                </.link>
              </div>
            </div>
            <.agent_list
              agents={Map.get(@sidebar, :agents, [])}
              current_agent_id={@current_agent_id}
            />
          </section>
        </div>

        <section aria-label="Your account" class="border-t border-line pt-3">
          <details id="account-menu" class="relative" phx-hook="Popover">
            <summary
              id="signed-in-member"
              class="flex cursor-pointer list-none items-center gap-2.5 rounded-md px-2 py-1.5 hover:bg-base-300 [&::-webkit-details-marker]:hidden"
            >
              <.avatar member={@current_scope.member} size="sidebar" decorative />
              <span class="min-w-0 flex-1 truncate text-author font-semibold">
                {@current_scope.member.name}
              </span>
              <.icon name="hero-chevron-up-down-micro" class="size-4 shrink-0 text-ink-muted" />
            </summary>
            <div class="absolute right-0 bottom-full left-0 z-30 mb-2 rounded-lg border border-line bg-base-100 p-2 shadow-lg">
              <ul class="space-y-0.5">
                <li>
                  <.link navigate={~p"/profile"} class="sidebar-link">
                    <.icon name="hero-user-circle" class="size-4 shrink-0" /> Profile
                  </.link>
                </li>
                <li :if={not Techat.Accounts.Member.guest?(@current_scope.member)}>
                  <.link navigate={~p"/agents"} class="sidebar-link">
                    <.icon name="hero-cpu-chip" class="size-4 shrink-0" /> Agents
                  </.link>
                </li>
                <li :if={not Techat.Accounts.Member.guest?(@current_scope.member)}>
                  <.link
                    id="tokens-link"
                    navigate={~p"/settings/tokens"}
                    class={[
                      "sidebar-link",
                      @current_page == :tokens && "bg-base-300 font-semibold text-base-content"
                    ]}
                    aria-current={if @current_page == :tokens, do: "page"}
                  >
                    <.icon name="hero-key" class="size-4 shrink-0" /> Connectors and tokens
                  </.link>
                </li>
                <li>
                  <.link
                    id="notifications-link"
                    navigate={~p"/settings/notifications"}
                    class={[
                      "sidebar-link",
                      @current_page == :notifications && "bg-base-300 font-semibold text-base-content"
                    ]}
                    aria-current={if @current_page == :notifications, do: "page"}
                  >
                    <.icon name="hero-bell" class="size-4 shrink-0" /> Notifications
                  </.link>
                </li>
                <li :if={@current_scope.member.role == "owner"}>
                  <.link navigate={~p"/members"} class="sidebar-link">
                    <.icon name="hero-users" class="size-4 shrink-0" /> Members
                  </.link>
                </li>
                <li :if={@current_scope.member.role == "owner"}>
                  <.link id="admin-link" navigate={~p"/admin"} class="sidebar-link">
                    <.icon name="hero-arrows-right-left" class="size-4 shrink-0" /> Connections
                  </.link>
                </li>
                <%!-- Single keys are out of reach on a touch screen. --%>
                <li class="hidden sm:block">
                  <button
                    id="shortcuts-link"
                    type="button"
                    class="sidebar-link w-full"
                    data-open-shortcuts
                  >
                    <.icon name="hero-command-line" class="size-4 shrink-0" /> Keyboard shortcuts
                  </button>
                </li>
                <li :if={help_url()}>
                  <a
                    id="help-link"
                    href={help_url()}
                    target="_blank"
                    rel="noopener noreferrer"
                    class="sidebar-link"
                  >
                    <.icon name="hero-question-mark-circle" class="size-4 shrink-0" /> Help
                    <span class="sr-only">(opens in a new tab)</span>
                  </a>
                </li>
                <%!-- Not shown when techat already runs as an installed app,
                  nor in the desktop app (data-desktop-app, set by app.js). --%>
                <li
                  id="install-item"
                  class="[@media(display-mode:standalone)]:hidden [[data-desktop-app]_&]:hidden"
                >
                  <.link
                    id="install-link"
                    navigate={~p"/settings/notifications#install"}
                    class="sidebar-link"
                  >
                    <.icon name="hero-arrow-down-tray" class="size-4 shrink-0" /> Install the app
                  </.link>
                </li>
              </ul>
              <div class="my-2 border-t border-line" />
              <div class="flex items-center justify-between gap-2 px-2 py-1">
                <span class="text-meta font-medium text-ink-muted">Theme</span>
                <.theme_toggle />
              </div>
              <div class="my-2 border-t border-line" />
              <.link
                id="sign-out"
                href={~p"/sign-out"}
                method="delete"
                class="sidebar-link"
              >
                <.icon name="hero-arrow-right-start-on-rectangle" class="size-4 shrink-0" /> Sign out
              </.link>
              <p id="techat-version" class="px-2 pt-2 text-meta font-medium text-ink-muted">
                techat {version()}
              </p>
            </div>
          </details>
        </section>
      </nav>

      <div class="flex min-w-0 flex-1 flex-col">
        <div
          :if={@update_ready}
          id="update-ready"
          role="status"
          class="flex flex-wrap items-center gap-x-3 gap-y-1 border-b border-line bg-base-200 px-4 py-2 text-body sm:px-6 [[data-update-later]_&]:hidden"
        >
          <p class="min-w-0 flex-1">techat was updated. Reload when it suits you.</p>
          <button
            type="button"
            class="btn btn-primary btn-sm"
            phx-click={JS.dispatch("techat:reload")}
          >
            Reload
          </button>
          <%!-- Kept on the page's root, which outlives a move to another
                page, so "Later" lasts until the next full load. --%>
          <button
            type="button"
            class="btn btn-ghost btn-sm"
            phx-click={JS.set_attribute({"data-update-later", "true"}, to: "html")}
          >
            Later
          </button>
        </div>
        <div :if={@fill} class="flex min-h-0 flex-1">
          <main id="main" tabindex="-1" class="flex min-w-0 flex-1 flex-col bg-base-100">
            {render_slot(@inner_block)}
          </main>
          {render_slot(@aside)}
        </div>
        <main :if={!@fill} id="main" tabindex="-1" class="flex-1 bg-base-100">
          <header
            :if={@header != []}
            class="flex min-h-14 items-center gap-2 border-b border-line bg-base-100 px-4 sm:px-6"
          >
            <.menu_button sidebar={@sidebar} threads_unread={@threads_unread} />
            <div class="flex min-w-0 flex-1 items-center justify-between gap-3">
              {render_slot(@header)}
            </div>
          </header>
          <header
            :if={@header == []}
            class="flex min-h-14 items-center gap-2 border-b border-line bg-base-100 px-4 lg:hidden"
          >
            <.menu_button sidebar={@sidebar} threads_unread={@threads_unread} />
            <span class="inline-flex items-center gap-2 text-title font-semibold">
              <.logo_mark class="size-6" /> techat
            </span>
          </header>
          <div class="px-4 py-6 sm:px-6">
            <div class="mx-auto max-w-3xl space-y-6">
              {render_slot(@inner_block)}
            </div>
          </div>
        </main>
      </div>
    </div>

    <.flash_group flash={@flash} />
    <dialog
      id="confirm-dialog"
      class="modal"
      aria-labelledby="confirm-dialog-message"
      phx-update="ignore"
    >
      <div class="modal-box max-w-sm rounded-xl border border-line bg-base-100 p-5 shadow-lg">
        <p id="confirm-dialog-message" class="text-body text-base-content"></p>
        <div class="mt-5 flex justify-end gap-2">
          <button id="confirm-dialog-cancel" type="button" class="btn btn-ghost btn-sm">
            Cancel
          </button>
          <button id="confirm-dialog-confirm" type="button" class="btn btn-error btn-sm">
            Confirm
          </button>
        </div>
      </div>
      <form method="dialog" class="modal-backdrop">
        <button type="submit" tabindex="-1">Close</button>
      </form>
    </dialog>
    <TechatWeb.ShortcutsComponents.shortcuts_dialog />
    <TechatWeb.QuickSwitcherComponents.quick_switcher
      rooms={@rooms}
      direct={Map.get(@sidebar, :direct, [])}
      counts={Map.get(@sidebar, :counts, %{})}
      viewer_id={@current_scope.member.id}
      current_room_id={@current_room_id}
    />
    <div id="clipboard-status" class="sr-only" role="status" aria-live="polite"></div>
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
            if (this.away) { this.away = false; this.say(false) }
          }
          this.events = ["keydown", "pointerdown", "pointermove", "wheel", "focus", "touchstart"]
          this.events.forEach(e => window.addEventListener(e, this.onActivity, {passive: true}))
          this.timer = setInterval(() => {
            if (!this.away && Date.now() - this.last >= AWAY_AFTER_MS) {
              this.away = true
              this.say(true)
            }
          }, 30 * 1000)
        },
        reconnected() { if (this.away) this.say(true) },
        // With the connection down nothing is said: joining again says it.
        say(away) { this.pushEvent("presence", {away}).catch(() => {}) },
        destroyed() {
          clearInterval(this.timer)
          this.events.forEach(e => window.removeEventListener(e, this.onActivity))
        }
      }
    </script>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".SearchKey">
      // The / key opens search, or focuses its box when already there, unless
      // a field has focus (then it types a slash) or a dialog is open (it
      // keeps the page until it is answered).
      export default {
        mounted() {
          this.onKey = event => {
            const target = event.target
            const typing = target instanceof HTMLElement &&
              (target.isContentEditable || ["INPUT", "TEXTAREA", "SELECT"].includes(target.tagName))
            if (event.key !== "/" || typing || event.ctrlKey || event.metaKey || event.altKey) return
            if (document.querySelector("dialog[open]")) return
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

  @doc """
  The menu button for the phone drawer, shown below 1024px at the left of
  each page's header bar with its unread count or waiting dot.
  """
  attr :sidebar, :map, required: true
  attr :threads_unread, :integer, default: 0

  def menu_button(assigns) do
    unread = Map.get(assigns.sidebar, :total, 0)
    questions = Map.get(assigns.sidebar, :questions, 0)

    assigns =
      assign(assigns,
        unread: unread,
        menu_label: menu_label(unread, questions, assigns.threads_unread),
        waiting?: questions > 0 or assigns.threads_unread > 0
      )

    ~H"""
    <button
      id="sidebar-open"
      type="button"
      class="btn btn-ghost btn-sm btn-square relative shrink-0 lg:hidden"
      phx-click={open_sidebar()}
      aria-controls="sidebar"
      aria-expanded="false"
      aria-label={@menu_label}
    >
      <.icon name="hero-bars-3" class="size-5" />
      <span
        :if={@unread > 0}
        id="menu-unread"
        class="absolute -top-1 -right-2 inline-grid h-4 min-w-4 place-items-center rounded-full bg-primary px-1 text-[10px] leading-none font-semibold tabular-nums text-primary-content"
        aria-hidden="true"
      >
        {if @unread > 99, do: "99+", else: @unread}
      </span>
      <span
        :if={@unread == 0 and @waiting?}
        id="menu-dot"
        class="absolute top-0 right-0 size-2.5 rounded-full border-2 border-base-100 bg-primary"
        aria-hidden="true"
      ></span>
    </button>
    """
  end

  # The drawer shows at once and then slides in: a class removed with a
  # transition goes only when the transition ends, and the drawer must be
  # showing for focus to move into it.
  defp open_sidebar do
    JS.remove_class("max-lg:hidden", to: "#sidebar")
    |> JS.transition(
      {"max-lg:transition-transform max-lg:duration-150 max-lg:ease-out motion-reduce:transition-none",
       "max-lg:-translate-x-full", "max-lg:translate-x-0"},
      to: "#sidebar",
      time: 150
    )
    |> JS.remove_class("hidden", to: "#sidebar-backdrop")
    |> JS.transition(
      {"transition-opacity duration-150 ease-out motion-reduce:transition-none", "opacity-0",
       "opacity-100"},
      to: "#sidebar-backdrop",
      time: 150
    )
    |> JS.set_attribute({"aria-expanded", "true"}, to: "#sidebar-open")
    |> JS.focus_first(to: "#sidebar")
  end

  defp close_sidebar do
    JS.add_class("max-lg:hidden",
      to: "#sidebar",
      transition:
        {"max-lg:transition-transform max-lg:duration-150 max-lg:ease-out motion-reduce:transition-none",
         "max-lg:translate-x-0", "max-lg:-translate-x-full"},
      time: 150
    )
    |> JS.add_class("hidden",
      to: "#sidebar-backdrop",
      transition:
        {"transition-opacity duration-150 ease-out motion-reduce:transition-none", "opacity-100",
         "opacity-0"},
      time: 150
    )
    # app.js puts focus back on the menu button, when the menu was open.
    |> JS.dispatch("techat:menu-closed", to: "#sidebar-open")
    |> JS.set_attribute({"aria-expanded", "false"}, to: "#sidebar-open")
  end

  # What the menu button says: what is unread behind it, in words.
  defp menu_label(unread, questions, threads) do
    parts =
      for {n, text} <- [
            {unread, "#{unread} unread"},
            {questions, "#{questions} waiting on you"},
            {threads, "threads with unread replies: #{threads}"}
          ],
          n > 0,
          do: text

    Enum.join(["Open the menu" | parts], ", ")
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
    <div class="flex min-h-dvh flex-col bg-base-200">
      <header class="flex items-center justify-between gap-4 px-4 py-3 sm:px-6">
        <.logo />
        <.theme_toggle />
      </header>
      <main id="main" tabindex="-1" class="flex flex-1 items-center justify-center px-4 py-8 sm:px-6">
        <div class="w-full max-w-sm space-y-6 rounded-xl border border-line bg-base-100 p-6 shadow-xs">
          <div class="space-y-2">
            <h1 class="text-display font-semibold">{@title}</h1>
            <p :if={@subtitle != []} class="text-body text-ink-muted">{render_slot(@subtitle)}</p>
          </div>
          {render_slot(@inner_block)}
        </div>
      </main>
    </div>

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
  The theme toggle: three buttons in a group (system, light, dark), the one
  in use `aria-pressed="true"`. `assets/js/theme.js` applies the theme
  before the page paints; the `.ThemeToggle` hook marks the button in use
  when the toggle mounts and whenever the theme changes, here or in another
  tab, and the marks survive the server's patches.
  """
  attr :id, :string, default: "theme-toggle"

  def theme_toggle(assigns) do
    ~H"""
    <div
      id={@id}
      role="group"
      aria-label="Theme"
      phx-hook=".ThemeToggle"
      class="inline-flex rounded-full border border-line bg-base-200 p-0.5"
    >
      <div class="relative grid grid-cols-3 items-center">
        <div
          aria-hidden="true"
          class="pointer-events-none absolute inset-y-0 left-0 w-1/3 rounded-full border border-line/60 bg-base-100 shadow-xs transition-[left] duration-150 ease-out [[data-theme=light]_&]:left-1/3 [[data-theme=dark]_&]:left-2/3 [[data-theme-source=system]_&]:!left-0 motion-reduce:transition-none"
        />

        <button
          :for={
            {theme, label, title, icon} <- [
              {"system", "Use the system theme", "System theme", "hero-computer-desktop-micro"},
              {"light", "Use the light theme", "Light theme", "hero-sun-micro"},
              {"dark", "Use the dark theme", "Dark theme", "hero-moon-micro"}
            ]
          }
          type="button"
          class="relative z-10 flex size-7 cursor-pointer items-center justify-center rounded-full text-ink-muted hover:text-base-content aria-pressed:text-base-content"
          phx-click={JS.dispatch("phx:set-theme")}
          phx-mounted={JS.ignore_attributes(["aria-pressed"])}
          data-phx-theme={theme}
          aria-pressed="false"
          aria-label={label}
          title={title}
        >
          <.icon name={icon} class="size-4" />
        </button>
      </div>
    </div>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".ThemeToggle">
      // Marks the button of the theme in use: "system" while the page
      // follows the system, else the theme chosen (theme.js keeps both on <html>).
      export default {
        mounted() {
          this.mark = () => {
            const root = document.documentElement
            const using = root.dataset.themeSource === "system" ? "system" : root.dataset.theme
            this.el.querySelectorAll("[data-phx-theme]").forEach(button =>
              button.setAttribute("aria-pressed", String(button.dataset.phxTheme === using)))
          }
          this.observer = new MutationObserver(this.mark)
          this.observer.observe(document.documentElement,
            {attributes: true, attributeFilter: ["data-theme", "data-theme-source"]})
          this.mark()
        },
        updated() { this.mark() },
        destroyed() { this.observer.disconnect() }
      }
    </script>
    """
  end
end
