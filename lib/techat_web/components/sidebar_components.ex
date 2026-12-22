defmodule TechatWeb.SidebarComponents do
  @moduledoc """
  The sidebar's parts added in M3: the unread badge, the avatar with presence, the
  "Mentions" link and the direct message list with its "New direct message"
  link. See `docs/DESIGN.md` section 6.
  """
  use Phoenix.Component
  use TechatWeb, :verified_routes

  import TechatWeb.CoreComponents, only: [icon: 1]
  import TechatWeb.MemberComponents, only: [avatar: 1]

  alias Techat.Chat.Room

  @doc """
  An unread count: `meta` size at 600 weight in `on-brand` on a `brand`
  fill, `radius-full`, at least 20px wide and 20px high (`.unread` in
  `docs/design/components-reference.css`). With mentions it starts with
  "@". Shows nothing at zero; past 99 it reads "99+".
  """
  attr :count, :integer, required: true
  attr :mentions, :integer, default: 0
  attr :label, :string, default: "unread"
  attr :id, :string, default: nil

  attr :tone, :string,
    default: "brand",
    values: ~w(brand waiting),
    doc: "`waiting` for questions waiting on you"

  def unread_badge(assigns) do
    ~H"""
    <span
      :if={@count > 0}
      id={@id}
      class={[
        "inline-grid h-5 min-w-5 shrink-0 place-items-center rounded-full px-1.5 text-meta leading-none font-semibold tabular-nums",
        if(@tone == "waiting",
          do: "bg-warning text-warning-content",
          else: "bg-primary text-primary-content"
        )
      ]}
    >
      <span>
        <span :if={@mentions > 0} aria-hidden="true">@</span>{if @count > 99,
          do: "99+",
          else: @count}
      </span>
      <span class="sr-only">
        {@label}{if @mentions > 0, do: ", #{@mentions} mentioning you"}
      </span>
    </span>
    """
  end

  @doc """
  A member's avatar with who is here on it (`.avatar-wrap`, `.presence` and
  `.presence--away` in `docs/design/components-reference.css`): online is a
  10px `success` dot at the avatar's lower right with a `surface-200`
  border, away the same dot hollow with an `ink-muted` ring, offline no dot.
  The status is always there as text for screen readers and as a title.
  """
  attr :member, :map, required: true
  attr :status, :atom, required: true, values: [:online, :away, :offline]
  attr :size, :string, default: "sidebar"
  attr :id, :string, default: nil

  def presence_avatar(assigns) do
    assigns = assign(assigns, :text, status_text(assigns.status))

    ~H"""
    <span
      id={@id}
      class="relative inline-flex shrink-0"
      title={@text}
      data-status={@status}
    >
      <.avatar member={@member} size={@size} decorative />
      <span
        :if={@status != :offline}
        class={[
          "absolute -right-px -bottom-px size-2.5 rounded-full border-2 border-base-200",
          @status == :online && "bg-success",
          @status == :away && "bg-base-200 shadow-[inset_0_0_0_2px_var(--color-ink-muted)]"
        ]}
        aria-hidden="true"
      ></span>
      <span class="sr-only">{@text}</span>
    </span>
    """
  end

  defp status_text(:online), do: "Online"
  defp status_text(:away), do: "Away"
  defp status_text(:offline), do: "Offline"

  @doc "The other member a direct message shows first: the first by name."
  def direct_face(%Room{members: members}, viewer_id) when is_list(members) do
    members |> Enum.reject(&(&1.id == viewer_id)) |> Enum.min_by(& &1.name, fn -> nil end)
  end

  @doc "The best status among the other members of a direct message."
  def direct_status(%Room{members: members}, viewer_id, presence) when is_list(members) do
    statuses = for m <- members, m.id != viewer_id, do: Map.get(presence, m.id, :offline)

    cond do
      :online in statuses -> :online
      :away in statuses -> :away
      true -> :offline
    end
  end

  def direct_status(_room, _viewer_id, _presence), do: :offline

  @doc "The \"Mentions\" link, with the count of unread mentions."
  attr :count, :integer, required: true
  attr :current, :boolean, default: false

  def mentions_link(assigns) do
    ~H"""
    <.link
      id="mentions-link"
      navigate={~p"/mentions"}
      class={["sidebar-link", @current && "bg-base-300 font-semibold text-base-content"]}
      aria-current={if @current, do: "page"}
    >
      <.icon name="hero-at-symbol" class="size-4 shrink-0" />
      <span class={["min-w-0 flex-1 truncate", @count > 0 && "font-semibold text-base-content"]}>
        Mentions
      </span>
      <.unread_badge id="mentions-count" count={@count} label="unread mentions" />
    </.link>
    <span id="push-adopt" phx-hook=".PushAdopt" hidden></span>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".PushAdopt">
      // Every signed-in page has the Mentions link, so this runs wherever the
      // app is opened. A browser that took notifications before devices
      // belonged to a session sends its subscription once per tab, and the
      // server ties that device, matched by endpoint and keys, to this
      // session (`POST /push/adopt`), so signing out removes it.
      export default {
        async mounted() {
          try {
            if (!("serviceWorker" in navigator) || !("PushManager" in window)) return
            if (!("Notification" in window) || Notification.permission !== "granted") return
            const registration = await navigator.serviceWorker.getRegistration("/")
            const subscription = await registration?.pushManager?.getSubscription()
            if (!subscription) return
            const json = subscription.toJSON()
            const done = "techat:push-adopted"
            if (sessionStorage.getItem(done) === json.endpoint) return
            const response = await fetch("/push/adopt", {
              method: "POST",
              credentials: "same-origin",
              headers: {"content-type": "application/json"},
              body: JSON.stringify({endpoint: json.endpoint, keys: json.keys}),
            })
            if (response.ok) sessionStorage.setItem(done, json.endpoint)
          } catch (_error) {}
        },
      }
    </script>
    """
  end

  @doc """
  The "Questions" link: the questions agents asked that wait on you, with
  their count in `waiting`.
  """
  attr :count, :integer, required: true
  attr :current, :boolean, default: false

  def questions_link(assigns) do
    ~H"""
    <.link
      id="questions-link"
      navigate={~p"/questions"}
      class={["sidebar-link", @current && "bg-base-300 font-semibold text-base-content"]}
      aria-current={if @current, do: "page"}
    >
      <.icon name="hero-question-mark-circle" class="size-4 shrink-0" />
      <span class={["min-w-0 flex-1 truncate", @count > 0 && "font-semibold text-base-content"]}>
        Questions
      </span>
      <.unread_badge id="questions-count" count={@count} label="waiting on you" tone="waiting" />
    </.link>
    """
  end

  @doc """
  The member's direct messages: the other members' names, a presence dot
  and the unread count.
  """
  attr :levels, :map, default: %{}
  attr :direct, :list, required: true
  attr :counts, :map, required: true
  attr :presence, :map, required: true
  attr :viewer_id, :integer, required: true
  attr :current_room_id, :integer, default: nil

  def direct_list(assigns) do
    ~H"""
    <ul id="direct-list" class="mt-1 space-y-0.5">
      <li
        :for={room <- @direct}
        id={"direct-link-#{room.id}"}
        class="group/dm relative flex items-center"
      >
        <.link
          navigate={~p"/rooms/#{room.slug}"}
          class={[
            "flex min-w-0 flex-1 items-center gap-2 rounded-md px-2 py-1.5 pr-8 pointer-coarse:pr-12 text-body text-ink-muted hover:bg-base-300 hover:text-base-content",
            room.id == @current_room_id && "bg-base-300 text-base-content",
            Map.has_key?(@counts, room.id) && "font-semibold text-base-content"
          ]}
          aria-current={if room.id == @current_room_id, do: "page"}
        >
          <.presence_avatar
            :if={face = direct_face(room, @viewer_id)}
            member={face}
            status={direct_status(room, @viewer_id, @presence)}
            size="small"
          />
          <span class="min-w-0 flex-1 truncate">{Room.label(room, @viewer_id)}</span>
          <.level_indicator level={@levels[room.id]} />
          <.unread_badge
            count={get_in(@counts, [room.id, :messages]) || 0}
            mentions={get_in(@counts, [room.id, :mentions]) || 0}
          />
        </.link>
        <button
          id={"close-direct-#{room.id}"}
          type="button"
          phx-click="close_direct"
          phx-value-id={room.id}
          aria-label="Close this conversation"
          title="Close this conversation"
          class="btn btn-ghost btn-xs btn-square absolute right-1 text-ink-muted opacity-0 hover:text-base-content group-hover/dm:opacity-100 group-focus-within/dm:opacity-100 focus-visible:opacity-100 [@media(hover:none)]:opacity-100"
        >
          <.icon name="hero-x-mark-micro" class="size-3.5" />
        </button>
      </li>
    </ul>
    """
  end

  @doc """
  A room's notification level after its name, when it is not Default: a
  bell-alert for Every message, an at-symbol for Mentions only, a crossed
  bell for Muted, each with its words for screen readers and as a title.
  """
  attr :level, :string, default: nil

  def level_indicator(assigns) do
    assigns = assign(assigns, :shown, level_mark(assigns.level))

    ~H"""
    <span
      :if={@shown}
      class="level-indicator inline-flex text-ink-muted"
      data-level={@level}
      title={elem(@shown, 1)}
    >
      <.icon name={elem(@shown, 0)} class="size-4" />
      <span class="sr-only">{elem(@shown, 1)}</span>
    </span>
    """
  end

  @doc """
  The member's own active agents in the sidebar, by name, each with its small
  avatar, name, and right-aligned state dot + word (`working`, `queued`,
  `asking`, `not connected`, or nothing when idle). With no agents, shows a
  single "Add an agent" row linking to `/agents?add=1`, where the heading's
  `+` goes too: both open Agents with the add form focused.
  """
  attr :agents, :list, required: true
  attr :current_agent_id, :integer, default: nil

  def agent_list(assigns) do
    ~H"""
    <ul id="sidebar-agents-list" class="mt-1 space-y-0.5">
      <li :if={@agents == []} id="sidebar-add-agent">
        <.link
          navigate={~p"/agents?add=1"}
          class="flex items-center gap-2 rounded-md px-2 py-1.5 text-body text-ink-muted hover:bg-base-300 hover:text-base-content"
        >
          <.icon name="hero-plus-micro" class="size-4 shrink-0" />
          <span class="min-w-0 flex-1 truncate">Add an agent</span>
        </.link>
      </li>
      <li
        :for={{agent, state} <- @agents}
        id={"sidebar-agent-#{agent.id}"}
        data-agent-state={state.kind}
      >
        <% word = agent_state_word(state.kind) %>
        <.link
          navigate={~p"/agents/#{agent.id}"}
          aria-current={if agent.id == @current_agent_id, do: "page"}
          class={[
            "flex items-center gap-2 rounded-md px-2 py-1.5 text-body text-ink-muted hover:bg-base-300 hover:text-base-content",
            agent.id == @current_agent_id && "bg-base-300 font-semibold text-base-content"
          ]}
        >
          <.avatar member={agent} size="small" decorative />
          <span class="min-w-0 flex-1 truncate" aria-hidden={not is_nil(word)}>{agent.name}</span>
          <span
            :if={word}
            class={[
              "inline-flex shrink-0 items-center gap-1 text-meta font-medium",
              agent_state_text_class(state.kind)
            ]}
            aria-hidden="true"
          >
            <span
              class={["size-1.5 shrink-0 rounded-full", agent_state_dot_class(state.kind)]}
              aria-hidden="true"
            ></span>
            <span>{word}</span>
          </span>
          <span :if={word} class="sr-only">{agent.name}, {word}</span>
        </.link>
      </li>
    </ul>
    """
  end

  defp agent_state_word(:working), do: "working"
  defp agent_state_word(:queued), do: "queued"
  defp agent_state_word(:asking), do: "asking"
  defp agent_state_word(:not_connected), do: "not connected"
  defp agent_state_word(:idle), do: nil

  defp agent_state_text_class(kind) when kind in [:working, :queued, :asking], do: "text-warning"
  defp agent_state_text_class(_), do: "text-ink-muted"

  defp agent_state_dot_class(kind) when kind in [:working, :queued, :asking], do: "bg-warning"
  defp agent_state_dot_class(_), do: "bg-ink-muted"

  defp level_mark("everything"), do: {"hero-bell-alert-mini", "Every message"}
  defp level_mark("mentions"), do: {"hero-at-symbol-mini", "Mentions only"}
  defp level_mark("muted"), do: {"hero-bell-slash-mini", "Muted"}
  defp level_mark(_level), do: nil
end
