defmodule TechatWeb.AgentsLive do
  @moduledoc """
  The agents pages, under the member's settings. `/agents` lists the
  person's own agents and adds new ones (showing the token once); for the
  owner of the install it also lists everyone else's, each with Revoke.
  `/agents/:id` is one agent: its owner renames it, sets its photo, makes a
  new token, adds it to rooms they are in or removes it, and revokes it; the
  install's owner may take it out of rooms they can read and revoke it. Every action calls
  `Techat.Accounts.Agents`, which checks who may.

  Right after an agent is added, and on its own page for its owner, the
  "Connect <name>" panel puts the first steps in one place: the owner's
  rooms as checkboxes, and the Claude Code, Codex and `curl` commands with
  this install's address (`TechatWeb.ConnectSnippets`), holding the token
  while it is on screen and `YOUR_TOKEN` after.
  """
  use TechatWeb, :live_view

  alias Techat.{Chat, RoomAlerts, Uploads}
  alias Techat.Accounts.{Admin, Agents}
  alias TechatWeb.{FormParams, Times}

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {zone, clock} =
      if connected?(socket),
        do: Times.from_connect_params(get_connect_params(socket)),
        else: Times.from_connect_params(nil)

    {:ok,
     socket
     |> assign(zone: zone, clock: clock, agents_listener: true)
     |> assign(
       page_title: "Agents",
       new_token: nil,
       new_agent: nil,
       panel_tab: "claude",
       agent: nil,
       photo_error: nil,
       focus_add?: false
     )
     |> assign(add_form: to_form(Agents.change_agent(), as: :agent))
     |> allow_upload(:photo,
       accept: :any,
       max_entries: 1,
       max_file_size: Uploads.max_photo_bytes(),
       auto_upload: true,
       validator: &TechatWeb.MessageFiles.reserve(scope.member.id, &1),
       writer: fn _name, entry, _socket ->
         {Techat.Uploads.PendingWriter, max_bytes: entry.client_size}
       end
     )}
  end

  @impl true
  def handle_params(%{"id" => id}, _uri, socket) do
    case Agents.get_agent(socket.assigns.current_scope, id) do
      {:ok, agent} -> {:noreply, socket |> assign(new_token: nil) |> load_agent(agent)}
      {:error, _} -> raise TechatWeb.NotFoundError
    end
  end

  def handle_params(params, _uri, socket) do
    {:noreply,
     socket
     |> assign(agent: nil, page_title: "Agents", focus_add?: params["add"] == "1")
     |> load_list()
     |> load_panel()}
  end

  defp load_list(socket) do
    scope = socket.assigns.current_scope
    mine = Agents.list_agents(scope)
    others = Agents.list_other_agents(scope)
    all = mine ++ others
    alert_hooks = RoomAlerts.hooks_by_agent_ids(Enum.map(all, & &1.id))
    states = Agents.states_for(all, scope)
    connectors = Agents.owner_connectors_by_ids(Enum.map(all, & &1.owner_id))

    assign(socket,
      mine: mine,
      others: others,
      alert_hooks: alert_hooks,
      states: states,
      connectors: connectors
    )
  end

  defp load_agent(socket, agent) do
    scope = socket.assigns.current_scope
    rooms = Agents.list_agent_rooms(scope, agent)
    states = Agents.states_for([agent], scope)
    connectors = Agents.owner_connectors_by_ids([agent.owner_id])

    assign(socket,
      tokens:
        case Agents.list_tokens(scope, agent.id) do
          {:ok, tokens} -> tokens
          _ -> []
        end,
      agent: agent,
      agent_state: Map.fetch!(states, agent.id),
      owner_connector: Map.get(connectors, agent.owner_id, %{count: 0, latest: nil}),
      alert_hook: RoomAlerts.hook_for_agent(agent.id),
      page_title: agent.name,
      own?: Agents.own?(scope, agent),
      agent_rooms: rooms,
      rename_form: to_form(Agents.change_agent(%{"name" => agent.name}), as: :agent),
      starters: Techat.Work.list_starters(scope, agent),
      starter_choices: Techat.Work.starter_choices(scope, agent)
    )
    |> load_panel()
  end

  # The agent the "Connect" panel is for: the one just added on `/agents`,
  # or on its own page the agent itself, for its owner, while it is active
  # and not a room alert endpoint. With it, its rooms as checkboxes: every
  # room the owner is in, and any other room the agent is still in.
  defp load_panel(socket) do
    scope = socket.assigns.current_scope

    agent =
      case socket.assigns do
        %{agent: %{} = agent, own?: true, alert_hook: nil} -> agent
        %{agent: nil, new_agent: %{} = agent} -> agent
        _ -> nil
      end

    if agent && is_nil(agent.deactivated_at) do
      in_rooms = Agents.list_agent_rooms(scope, agent)
      in_ids = MapSet.new(in_rooms, & &1.id)
      mine = Chat.list_my_rooms(scope)
      mine_ids = MapSet.new(mine, & &1.id)
      others = Enum.reject(in_rooms, &MapSet.member?(mine_ids, &1.id))

      rooms =
        (mine ++ others)
        |> Enum.sort_by(&{String.downcase(&1.name), &1.id})
        |> Enum.map(&{&1, MapSet.member?(in_ids, &1.id)})

      assign(socket, panel_agent: agent, panel_rooms: rooms)
    else
      assign(socket, panel_agent: nil, panel_rooms: [])
    end
  end

  defp reload(socket) do
    case Agents.get_agent(socket.assigns.current_scope, socket.assigns.agent.id) do
      {:ok, agent} -> load_agent(socket, agent)
      {:error, _} -> push_navigate(socket, to: ~p"/agents")
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rooms={@sidebar_rooms}
      threads_unread={@sidebar_threads_unread}
      sidebar={@sidebar}
      presence={@presence}
      update_ready={@update_ready?}
      current_agent_id={@agent && @agent.id}
    >
      <:header>
        <h1 :if={!@agent} class="text-title font-semibold">Agents</h1>
        <div :if={@agent} class="flex min-w-0 items-center gap-2">
          <.link
            navigate={~p"/agents"}
            class="shrink-0 text-meta font-medium text-primary underline"
          >
            All agents
          </.link>
          <span class="text-ink-muted" aria-hidden="true">/</span>
          <h1 class="min-w-0 truncate text-title font-semibold">{@agent.name}</h1>
        </div>
      </:header>
      <%= if @agent do %>
        <.agent_page {assigns} />
      <% else %>
        <.index_page {assigns} />
      <% end %>
    </Layouts.app>
    """
  end

  defp index_page(assigns) do
    ~H"""
    <p class="text-body text-ink-muted">
      An agent is a member that posts, reads and asks questions through techat's API with a
      token. It belongs to you, shows as yours wherever it appears, and is in only the rooms
      you add it to.
    </p>

    <section aria-labelledby="add-heading" class="space-y-3">
      <h2 id="add-heading" class="text-author font-semibold">Add an agent</h2>
      <.form for={@add_form} id="add-agent-form" phx-submit="add" phx-change="validate_add">
        <.input
          field={@add_form[:name]}
          type="text"
          label="Agent name"
          required
          phx-mounted={@focus_add? && JS.focus()}
        />
        <.button variant="primary" phx-disable-with="Adding…">Add agent</.button>
      </.form>
      <.one_time_token :if={@new_token} token={@new_token} />
      <.connect_panel
        :if={@panel_agent}
        agent={@panel_agent}
        rooms={@panel_rooms}
        token={@new_token}
        tab={@panel_tab}
      />
    </section>

    <section aria-labelledby="mine-heading" class="space-y-2">
      <h2 id="mine-heading" class="text-author font-semibold">Your agents</h2>
      <p :if={@mine == []} id="no-agents" class={empty_state_class()}>
        You have no agents yet.
      </p>
      <ul id="my-agents" class="divide-y divide-line">
        <.agent_row
          :for={agent <- @mine}
          agent={agent}
          state={Map.fetch!(@states, agent.id)}
          connector={Map.get(@connectors, agent.owner_id, %{count: 0, latest: nil})}
          alert_hook={@alert_hooks[agent.id]}
          owner?={Admin.owner?(@current_scope)}
          own?={true}
          zone={@zone}
          clock={@clock}
          revoke?={false}
        />
      </ul>
    </section>

    <section :if={@others != []} aria-labelledby="others-heading" class="space-y-2">
      <h2 id="others-heading" class="text-author font-semibold">Everyone else's agents</h2>
      <p class="text-meta font-medium text-ink-muted">
        As the owner of this install you can revoke any agent.
      </p>
      <ul id="other-agents" class="divide-y divide-line">
        <.agent_row
          :for={agent <- @others}
          agent={agent}
          state={Map.fetch!(@states, agent.id)}
          connector={Map.get(@connectors, agent.owner_id, %{count: 0, latest: nil})}
          alert_hook={@alert_hooks[agent.id]}
          owner?={Admin.owner?(@current_scope)}
          own?={false}
          zone={@zone}
          clock={@clock}
          revoke?={true}
        />
      </ul>
    </section>
    """
  end

  attr :agent, :map, required: true
  attr :state, :map, required: true
  attr :connector, :map, required: true
  attr :alert_hook, :map, default: nil
  attr :owner?, :boolean, default: false
  attr :own?, :boolean, default: false
  attr :zone, :string, required: true
  attr :clock, :atom, default: :h24
  attr :revoke?, :boolean, required: true

  defp agent_row(assigns) do
    ~H"""
    <li id={"agent-#{@agent.id}"} class="flex flex-wrap items-center gap-3 py-3">
      <.avatar member={@agent} size="sidebar" decorative />
      <div class="min-w-0 flex-1 space-y-0.5">
        <.member_name member={@agent} class="text-body font-semibold" />
        <p :if={@alert_hook} class="text-meta font-medium text-ink-muted">
          Room alert endpoint for #{@alert_hook.room.name}; manage on
          <%= if @owner? do %>
            <.link navigate={~p"/admin"} class="text-primary underline">Connections</.link>
          <% else %>
            Connections
          <% end %>
        </p>
        <div :if={is_nil(@alert_hook)} class="space-y-0.5 text-meta font-medium text-ink-muted">
          <%= if @agent.deactivated_at do %>
            <p>Revoked</p>
          <% else %>
            <p class="flex flex-wrap items-center gap-x-2 gap-y-0.5">
              <.agent_state_text state={@state} zone={@zone} clock={@clock} />
              <.link
                :if={@state.has_work?}
                id={"agent-work-#{@agent.id}"}
                navigate={~p"/work?agent=#{@agent.id}"}
                class="text-primary underline"
              >
                See its work
              </.link>
            </p>
            <p><.connector_line connector={@connector} own?={@own?} /></p>
          <% end %>
        </div>
      </div>
      <.link navigate={~p"/agents/#{@agent.id}"} class="btn btn-sm">
        Settings<span class="sr-only"> for {@agent.name}</span>
      </.link>
      <button
        :if={@revoke? and is_nil(@alert_hook) and is_nil(@agent.deactivated_at)}
        type="button"
        class="btn btn-sm btn-error btn-outline"
        phx-click="revoke"
        phx-value-id={@agent.id}
        data-confirm={"Revoke #{@agent.name}? All its tokens stop working at once."}
      >
        Revoke<span class="sr-only">{@agent.name}</span>
      </button>
    </li>
    """
  end

  defp agent_page(assigns) do
    ~H"""
    <div class="flex items-start gap-4">
      <.avatar member={@agent} size="profile" decorative />
      <div class="min-w-0 space-y-1">
        <p class="truncate text-title font-semibold">{@agent.name}</p>
        <span
          id="agent-owner-badge"
          class="agent-badge inline-flex h-5 min-w-0 max-w-full items-center gap-1 whitespace-nowrap rounded-sm bg-agent-tint px-1.5 text-meta font-semibold text-secondary"
          title={TechatWeb.MemberComponents.label(@agent)}
        >
          <.icon name="hero-cpu-chip-micro" class="size-3 shrink-0" />
          <span class="sr-only">Agent:</span>
          <span class="min-w-0 truncate">{if @own?, do: "yours", else: @agent.owner.name}</span>
        </span>
        <div class="space-y-0.5 text-meta font-medium text-ink-muted">
          <%= if @agent.deactivated_at do %>
            <p>Revoked. Its messages stay; it can no longer read or post.</p>
          <% else %>
            <%= if is_nil(@alert_hook) do %>
              <p class="flex flex-wrap items-center gap-x-2 gap-y-0.5">
                <.agent_state_text state={@agent_state} zone={@zone} clock={@clock} />
                <.link
                  :if={@agent_state.has_work?}
                  id="agent-see-work"
                  navigate={~p"/work?agent=#{@agent.id}"}
                  class="text-primary underline"
                >
                  See its work
                </.link>
              </p>
              <p><.connector_line connector={@owner_connector} own?={@own?} /></p>
            <% else %>
              <p><.last_active at={@agent.last_used_at} zone={@zone} clock={@clock} /></p>
            <% end %>
          <% end %>
        </div>
      </div>
    </div>

    <%= if is_nil(@agent.deactivated_at) do %>
      <.connect_panel
        :if={@panel_agent}
        agent={@panel_agent}
        rooms={@panel_rooms}
        token={@new_token}
        tab={@panel_tab}
      />
      <p
        :if={@alert_hook}
        id="alert-agent-note"
        class="rounded-md bg-base-200 p-4 text-body text-ink-muted"
      >
        Room alert endpoint for #{@alert_hook.room.name}; manage on
        <%= if Admin.owner?(@current_scope) do %>
          <.link navigate={~p"/admin"} class="text-primary underline">Connections</.link>
        <% else %>
          Connections
        <% end %>.
      </p>

      <section
        :if={@own?}
        aria-labelledby="agent-name-heading"
        class="space-y-3 border-t border-line pt-6"
      >
        <h2 id="agent-name-heading" class="text-author font-semibold">Name</h2>
        <.form for={@rename_form} id="rename-agent-form" phx-submit="rename">
          <.input field={@rename_form[:name]} type="text" label="Agent name" required />
          <.button variant="primary" phx-disable-with="Saving…">Save name</.button>
        </.form>
      </section>

      <section
        :if={@own?}
        aria-labelledby="agent-photo-heading"
        class="space-y-3 border-t border-line pt-6"
      >
        <h2 id="agent-photo-heading" class="text-author font-semibold">Photo</h2>
        <p class="text-meta font-medium text-ink-muted">
          A PNG, JPEG or WebP image up to {Uploads.max_photo_mb()} MB. It shows in a circle.
        </p>
        <.form
          for={%{}}
          as={:photo}
          id="agent-photo-form"
          phx-change="validate_photo"
          phx-submit="save_photo"
          class="space-y-3"
        >
          <.field_label for={@uploads.photo.ref}>Choose a photo</.field_label>
          <.live_file_input
            upload={@uploads.photo}
            accept="image/png,image/jpeg,image/webp"
            class="file-input w-full max-w-sm"
          />
          <p
            :for={error <- photo_entry_errors(@uploads.photo)}
            class="text-meta font-medium text-error"
            role="alert"
          >
            {photo_refusal(error)}
          </p>
          <p :if={@photo_error} id="photo-error" class="text-meta font-medium text-error" role="alert">
            {@photo_error}
          </p>
          <div class="flex flex-wrap gap-2">
            <.button variant="primary" phx-disable-with="Saving…">Save photo</.button>
            <button
              :if={@agent.photo_id}
              id="remove-photo"
              type="button"
              class="btn"
              phx-click="remove_photo"
            >
              Remove photo
            </button>
          </div>
        </.form>
      </section>

      <section
        :if={is_nil(@alert_hook) and !@own?}
        aria-labelledby="agent-rooms-heading"
        class="space-y-3 border-t border-line pt-6"
      >
        <h2 id="agent-rooms-heading" class="text-author font-semibold">Rooms</h2>
        <p class="text-meta font-medium text-ink-muted">
          As the owner of this install you can take it out of rooms you can read. Only its
          owner adds it to rooms.
        </p>
        <p :if={@agent_rooms == []} id="no-agent-rooms" class={empty_state_class()}>
          It is in no room yet.
        </p>
        <ul id="agent-rooms" class="divide-y divide-line">
          <li
            :for={room <- @agent_rooms}
            id={"agent-room-#{room.id}"}
            class="flex items-center gap-3 py-2"
          >
            <span class="min-w-0 flex-1 truncate text-body">{room.name}</span>
            <button
              type="button"
              class="btn btn-sm"
              phx-click="remove_room"
              phx-value-room-id={room.id}
              data-confirm={"#{@agent.name} leaves ##{room.name}, and its waiting questions there are withdrawn."}
            >
              Remove<span class="sr-only"> from {room.name}</span>
            </button>
          </li>
        </ul>
      </section>

      <section
        :if={@own? and is_nil(@alert_hook)}
        aria-labelledby="starters-heading"
        class="space-y-3 border-t border-line pt-6"
      >
        <h2 id="starters-heading" class="text-author font-semibold">Who may ask it to start</h2>
        <p class="text-meta font-medium text-ink-muted">
          You can always ask your agent to start work from a room; your connector starts it on
          your computer. Allow others by name, and they can ask too.
        </p>
        <p :if={@starters == []} id="no-starters" class={empty_state_class()}>
          Only you.
        </p>
        <ul id="starters" class="divide-y divide-line">
          <li :for={m <- @starters} id={"starter-#{m.id}"} class="flex items-center gap-3 py-2">
            <span class="min-w-0 flex-1 truncate text-body">{m.name}</span>
            <button
              type="button"
              class="btn btn-sm"
              phx-click="remove_starter"
              phx-value-member-id={m.id}
              data-confirm={"Stop #{m.name} asking #{@agent.name} to start? Their queued requests are cancelled."}
            >
              Remove<span class="sr-only">{m.name}</span>
            </button>
          </li>
        </ul>
        <form
          :if={@starter_choices != []}
          id="add-starter-form"
          phx-submit="allow_starter"
          class="flex flex-wrap items-end gap-2"
        >
          <div class="min-w-0 flex-1">
            <.field_label for="add-starter-select">Allow a member</.field_label>
            <select id="add-starter-select" name="member_id" class="select w-full">
              <option :for={m <- @starter_choices} value={m.id}>{m.name}</option>
            </select>
          </div>
          <button type="submit" class="btn btn-sm">Allow</button>
        </form>
      </section>

      <section
        :if={is_nil(@alert_hook)}
        id="agent-tokens"
        aria-labelledby="token-heading"
        class="space-y-3 border-t border-line pt-6"
      >
        <h2 id="token-heading" class="text-author font-semibold">Tokens and access</h2>
        <div :if={@own?} class="space-y-3">
          <div
            :for={token <- @tokens}
            id={"agent-token-#{token.id}"}
            class="flex flex-wrap items-center justify-between gap-2"
          >
            <div class="min-w-0">
              <p class="break-all font-medium">{token.name}</p>
              <p class="text-meta text-ink-muted">
                <.last_active at={token.last_used_at} zone={@zone} clock={@clock} />
              </p>
            </div>
            <button
              type="button"
              class="btn btn-sm btn-error btn-outline"
              phx-click="revoke_token"
              phx-value-id={token.id}
              data-confirm={"Revoke #{token.name}? Anything using this token will lose access."}
            >
              Revoke token<span class="sr-only">{token.name}</span>
            </button>
          </div>
          <form id="add-token" phx-submit="add_token" class="flex flex-wrap items-end gap-2">
            <div>
              <.field_label for="add-token-name">Token name</.field_label>
              <input
                id="add-token-name"
                type="text"
                name="name"
                class="input"
                maxlength="64"
                required
              />
            </div>
            <button type="submit" class="btn btn-sm">Add token</button>
          </form>
          <.one_time_token :if={@new_token} token={@new_token} />
        </div>
        <div class="flex flex-wrap gap-2">
          <button
            :if={Enum.any?(@tokens, &(&1.name == "primary"))}
            id="new-token"
            type="button"
            class="btn btn-sm"
            phx-click="new_token"
            data-confirm="Replace primary? The current primary token stops working at once."
          >
            Replace primary
          </button>
          <button
            id="revoke-agent"
            type="button"
            class="btn btn-sm btn-error btn-outline"
            phx-click="revoke"
            phx-value-id={@agent.id}
            data-confirm={"Revoke #{@agent.name}? All its tokens stop working at once and its waiting questions are withdrawn."}
          >
            Revoke agent
          </button>
        </div>
      </section>
    <% end %>
    """
  end

  attr :agent, :map, required: true
  attr :rooms, :list, required: true
  attr :token, :string, default: nil
  attr :tab, :string, required: true

  # "Connect <name>": its rooms, then the command for its client. Ticking a
  # room adds the agent at once; unticking asks first, as Remove does.
  defp connect_panel(assigns) do
    assigns =
      assign(assigns, tabs: TechatWeb.ConnectSnippets.tabs(assigns.token || "YOUR_TOKEN"))

    ~H"""
    <section
      id="connect-panel"
      aria-labelledby="connect-heading"
      class="space-y-4 rounded-md border border-line bg-base-200 p-4"
    >
      <h2 id="connect-heading" class="text-author font-semibold break-words">
        Connect {@agent.name}
      </h2>
      <div class="space-y-2">
        <h3 class="text-body font-semibold">1. Rooms</h3>
        <p class="text-meta font-medium text-ink-muted">
          It reads and posts only in the rooms you tick. You can add it to rooms you are in.
        </p>
        <p :if={@rooms == []} id="no-connect-rooms" class={empty_state_class()}>
          You are in no room yet.
          <.link navigate={~p"/rooms"} class="text-primary underline">Browse rooms</.link>
        </p>
        <fieldset :if={@rooms != []} id="connect-rooms" class="min-w-0 space-y-1">
          <legend class={["sr-only", field_label_class()]}>Rooms {@agent.name} is in</legend>
          <label
            :for={{room, in?} <- @rooms}
            id={"connect-room-#{room.id}"}
            class="flex min-w-0 items-center gap-2 text-body"
          >
            <input
              type="checkbox"
              class="checkbox checkbox-sm"
              checked={in?}
              phx-click={if in?, do: "remove_room", else: "add_room"}
              phx-value-room_id={room.id}
              phx-value-room-id={room.id}
              data-confirm={
                in? && "Take #{@agent.name} out of #{room.name}? It can no longer read or post there."
              }
            />
            <span class="min-w-0 truncate">{room.name}</span>
          </label>
        </fieldset>
      </div>

      <div class="space-y-2">
        <h3 class="text-body font-semibold">2. Connect</h3>
        <div role="group" aria-label="Client" class="flex flex-wrap gap-1">
          <button
            :for={{key, label, _snippet} <- @tabs}
            id={"connect-tab-#{key}"}
            type="button"
            class={["btn btn-sm", if(@tab == key, do: "btn-primary", else: "btn-ghost")]}
            aria-pressed={to_string(@tab == key)}
            phx-click="panel_tab"
            phx-value-tab={key}
          >
            {label}
          </button>
        </div>
        <div :for={{key, label, snippet} <- @tabs} :if={@tab == key} class="space-y-2">
          <.field_label for={"connect-snippet-#{key}"}>{snippet_hint(key)}</.field_label>
          <textarea
            id={"connect-snippet-#{key}"}
            readonly
            wrap="off"
            rows={snippet |> String.split("\n") |> length()}
            aria-label={"#{label} command"}
            class="textarea block w-full resize-none overflow-x-auto bg-base-100 text-code font-mono"
          >{snippet}</textarea>
          <div class="flex flex-wrap items-center gap-2">
            <button
              id="connect-copy"
              type="button"
              class="btn btn-sm"
              phx-click={
                JS.dispatch("techat:copy",
                  to: "#connect-snippet-#{key}",
                  detail: %{note: "connect-copied"}
                )
              }
            >
              Copy
            </button>
            <span
              id="connect-copied"
              class="hidden text-meta font-medium text-success"
              aria-live="polite"
            >
              Copied.
            </span>
          </div>
        </div>
        <p :if={@token} id="connect-token-note" class="text-meta font-medium text-ink-muted">
          The command holds the token. Keep it out of files you commit.
        </p>
        <p :if={!@token} id="connect-token-note" class="text-meta font-medium text-ink-muted">
          Put the agent's token where it says YOUR_TOKEN. If the first one is lost, add a token
          under <.link
            navigate={~p"/agents/#{@agent.id}" <> "#agent-tokens"}
            class="text-primary underline"
          >Tokens and access</.link>.
        </p>
      </div>
    </section>
    """
  end

  defp snippet_hint("claude"), do: "Run this where you use Claude Code."
  defp snippet_hint("codex"), do: "Run this where you use Codex."

  defp snippet_hint("curl"),
    do: "Any MCP client: this lists techat's tools, to check the address and token."

  attr :token, :string, required: true

  # The one-time pattern of docs/DESIGN.md section 6, for a token.
  defp one_time_token(assigns) do
    ~H"""
    <div id="new-token-box" class="space-y-2 rounded-md bg-base-200 p-3">
      <.field_label for="new-token-value">The agent's token</.field_label>
      <div class="flex gap-2">
        <input
          id="new-token-value"
          type="text"
          readonly
          value={@token}
          class="input w-full text-code font-mono"
        />
        <button
          type="button"
          class="btn"
          phx-click={
            JS.dispatch("techat:copy", to: "#new-token-value", detail: %{note: "token-copied"})
          }
        >
          Copy
        </button>
      </div>
      <p id="token-copied" class="hidden text-meta font-medium text-success" aria-live="polite">
        Copied.
      </p>
      <p class="text-meta font-medium text-ink-muted">
        This is the only time the token is shown. Copy it now and give it to the agent as
        Authorization: Bearer and the token.
      </p>
    </div>
    """
  end

  ## Events

  @impl true
  def handle_event("validate_add", params, socket) do
    changeset = Agents.change_agent(FormParams.fields(params, "agent"))
    {:noreply, assign(socket, add_form: to_form(changeset, as: :agent, action: :validate))}
  end

  def handle_event("add", params, socket) do
    case Agents.add_agent(socket.assigns.current_scope, FormParams.fields(params, "agent")) do
      {:ok, agent, token} ->
        {:noreply,
         socket
         |> assign(
           new_token: token,
           new_agent: agent,
           add_form: to_form(Agents.change_agent(), as: :agent)
         )
         |> put_flash(:info, "#{agent.name} was added. Copy its token, then connect it below.")
         |> load_list()
         |> load_panel()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, add_form: to_form(changeset, as: :agent))}

      {:error, :too_fast} ->
        {:noreply,
         put_flash(socket, :error, "You are adding agents too fast. Wait a minute and try again.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "The agent was not added. Reload and try again.")}
    end
  end

  def handle_event("revoke", %{"id" => id}, socket) do
    if alert_agent?(socket, id) do
      {:noreply, socket}
    else
      case Agents.revoke_agent(socket.assigns.current_scope, id) do
        {:ok, agent} ->
          socket =
            put_flash(
              socket,
              :info,
              "#{agent.name} is revoked. All its tokens have stopped working."
            )

          {:noreply, if(socket.assigns.agent, do: reload(socket), else: load_list(socket))}

        {:error, _} ->
          {:noreply,
           put_flash(
             socket,
             :error,
             "Could not revoke that agent. Reload the page and try again."
           )}
      end
    end
  end

  def handle_event("rename", params, %{assigns: %{agent: %{} = agent}} = socket) do
    attrs = FormParams.fields(params, "agent")

    case Agents.rename_agent(socket.assigns.current_scope, agent.id, attrs) do
      {:ok, _agent} ->
        {:noreply, socket |> put_flash(:info, "Name saved.") |> reload()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, rename_form: to_form(changeset, as: :agent))}

      {:error, _} ->
        {:noreply,
         put_flash(socket, :error, "Could not rename this agent. Reload the page and try again.")}
    end
  end

  def handle_event("revoke_token", _params, %{assigns: %{alert_hook: %{}}} = socket),
    do: {:noreply, socket}

  def handle_event("revoke_token", %{"id" => id}, %{assigns: %{agent: %{} = agent}} = socket) do
    case Agents.revoke_token(socket.assigns.current_scope, agent.id, id) do
      :ok ->
        {:noreply,
         socket |> assign(new_token: nil) |> reload() |> put_flash(:info, "Token revoked.")}

      _ ->
        {:noreply,
         socket
         |> reload()
         |> put_flash(:error, "Could not revoke that token. Reload the page and try again.")}
    end
  end

  def handle_event(event, _params, %{assigns: %{alert_hook: %{}}} = socket)
      when event in ["new_token", "add_token", "add_room", "remove_room"],
      do: {:noreply, socket}

  def handle_event("panel_tab", %{"tab" => tab}, socket) when tab in ~w(claude codex curl),
    do: {:noreply, assign(socket, panel_tab: tab)}

  # On `/agents`, the rooms of the agent just added, from its panel.
  def handle_event("add_room", %{"room_id" => room_id}, %{assigns: %{agent: nil}} = socket) do
    case socket.assigns.new_agent do
      %{} = a ->
        case Agents.add_to_room(socket.assigns.current_scope, a.id, room_id) do
          {:ok, room} ->
            {:noreply,
             socket |> put_flash(:info, "#{a.name} was added to #{room.name}.") |> load_panel()}

          {:error, _} ->
            {:noreply,
             socket
             |> put_flash(:error, "That room cannot take this agent. Reload the page.")
             |> load_panel()}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("remove_room", %{"room-id" => room_id}, %{assigns: %{agent: nil}} = socket) do
    case socket.assigns.new_agent do
      %{} = a ->
        case Agents.remove_from_room(socket.assigns.current_scope, a.id, room_id) do
          {:ok, room} ->
            {:noreply, socket |> put_flash(:info, "#{a.name} left #{room.name}.") |> load_panel()}

          {:error, _} ->
            {:noreply, load_panel(socket)}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event(event, params, %{assigns: %{agent: %{} = agent}} = socket)
      when event in ["new_token", "add_token"] do
    scope = socket.assigns.current_scope

    result =
      case event do
        "new_token" -> Agents.new_token(scope, agent.id)
        "add_token" -> Agents.add_token(scope, agent.id, params["name"])
      end

    case result do
      {:ok, token} ->
        {:noreply,
         socket
         |> reload()
         |> assign(new_token: token)
         |> put_flash(:info, "Copy the new token under Tokens and access.")}

      {:error, :name_taken} ->
        {:noreply, put_flash(socket, :error, "That token name is in use. Choose another.")}

      {:error, :invalid_name} ->
        {:noreply, put_flash(socket, :error, "Use a token name of 1 to 64 printable characters.")}

      {:error, :too_fast} ->
        {:noreply,
         put_flash(socket, :error, "You are making tokens too fast. Wait a minute and try again.")}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  def handle_event("add_room", %{"room_id" => room_id}, %{assigns: %{agent: %{} = a}} = socket) do
    case Agents.add_to_room(socket.assigns.current_scope, a.id, room_id) do
      {:ok, room} ->
        {:noreply, socket |> put_flash(:info, "#{a.name} was added to #{room.name}.") |> reload()}

      {:error, _} ->
        {:noreply,
         socket
         |> put_flash(:error, "That room cannot take this agent. Reload the page.")
         |> reload()}
    end
  end

  def handle_event("remove_room", %{"room-id" => room_id}, %{assigns: %{agent: %{} = a}} = socket) do
    case Agents.remove_from_room(socket.assigns.current_scope, a.id, room_id) do
      {:ok, room} ->
        {:noreply, socket |> put_flash(:info, "#{a.name} left #{room.name}.") |> reload()}

      {:error, _} ->
        {:noreply,
         socket
         |> put_flash(
           :error,
           "Could not remove #{a.name} from that room. Reload the page and try again."
         )
         |> reload()}
    end
  end

  def handle_event("allow_starter", %{"member_id" => id}, %{assigns: %{agent: %{} = a}} = socket) do
    case Techat.Work.allow_starter(socket.assigns.current_scope, a.id, id) do
      {:ok, member} ->
        {:noreply,
         socket |> put_flash(:info, "#{member.name} may ask #{a.name} to start.") |> reload()}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "That member cannot be allowed. Reload the page.")}
    end
  end

  def handle_event(
        "remove_starter",
        %{"member-id" => id},
        %{assigns: %{agent: %{} = a}} = socket
      ) do
    case Techat.Work.remove_starter(socket.assigns.current_scope, a.id, id) do
      :ok -> {:noreply, socket |> put_flash(:info, "Removed.") |> reload()}
      {:error, _} -> {:noreply, socket}
    end
  end

  def handle_event("validate_photo", _params, socket),
    do: {:noreply, assign(socket, photo_error: nil)}

  def handle_event("save_photo", _params, %{assigns: %{agent: %{} = agent}} = socket) do
    scope = socket.assigns.current_scope
    upload = socket.assigns.uploads.photo

    cond do
      Enum.any?(upload.entries, &(not &1.valid?)) ->
        # The refusal already shows under the file; saying it again adds nothing.
        error =
          if photo_entry_errors(upload) == [],
            do: "This file cannot be a photo. Choose another."

        {:noreply, assign(socket, photo_error: error)}

      upload.entries == [] ->
        {:noreply, assign(socket, photo_error: "Choose a photo first.")}

      Enum.any?(upload.entries, &(not &1.done?)) ->
        {:noreply,
         assign(socket, photo_error: "Wait for the photo to finish uploading, then save.")}

      true ->
        [result] =
          consume_uploaded_entries(socket, :photo, fn %{path: path}, entry ->
            {:ok, Uploads.set_photo(scope, agent.id, %{path: path, name: entry.client_name})}
          end)

        case result do
          {:ok, _member} ->
            {:noreply,
             socket |> assign(photo_error: nil) |> put_flash(:info, "Photo saved.") |> reload()}

          {:error, reason} ->
            {:noreply, assign(socket, photo_error: photo_refusal(reason))}
        end
    end
  end

  def handle_event("remove_photo", _params, %{assigns: %{agent: %{} = agent}} = socket) do
    case Uploads.remove_photo(socket.assigns.current_scope, agent.id) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, "Photo removed.") |> reload()}
      {:error, _} -> {:noreply, socket}
    end
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def handle_info(msg, socket)
      when msg in [:questions_changed, :agents_changed] or elem(msg, 0) == :work_changed do
    {:noreply,
     if(socket.assigns.agent, do: reload(socket), else: socket |> load_list() |> load_panel())}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  attr :state, :map, required: true
  attr :zone, :string, required: true
  attr :clock, :atom, default: :h24

  defp agent_state_text(assigns) do
    ~H"""
    <%= case @state.kind do %>
      <% :working -> %>
        <span class="inline-flex items-center gap-1 text-warning">
          <span class="size-1.5 shrink-0 rounded-full bg-warning" aria-hidden="true"></span>
          Working on {@state.started_count} {if @state.started_count == 1,
            do: "request",
            else: "requests"}
        </span>
      <% :queued -> %>
        <span class="inline-flex items-center gap-1 text-warning">
          <span class="size-1.5 shrink-0 rounded-full bg-warning" aria-hidden="true"></span>
          {@state.queued_count} {if @state.queued_count == 1, do: "request", else: "requests"} queued
        </span>
      <% :asking -> %>
        <span class="inline-flex items-center gap-1 text-warning">
          <span class="size-1.5 shrink-0 rounded-full bg-warning" aria-hidden="true"></span>
          Waiting on {@state.asking_name} to answer
        </span>
      <% :idle -> %>
        <span>
          Idle since
          <time
            datetime={Times.iso(@state.last_used_at)}
            title={Times.full(@state.last_used_at, @zone, @clock)}
          >
            {Times.short(@state.last_used_at, @zone, @clock)}
          </time>
        </span>
      <% :not_connected -> %>
        <span class="inline-flex items-center gap-1 text-ink-muted">
          <span class="size-1.5 shrink-0 rounded-full bg-ink-muted" aria-hidden="true"></span>
          Not connected yet
        </span>
    <% end %>
    """
  end

  attr :connector, :map, required: true
  attr :own?, :boolean, required: true

  defp connector_line(assigns) do
    now = DateTime.utc_now(:second)
    latest = assigns.connector.latest

    recent =
      if latest && latest.last_seen_at && DateTime.diff(now, latest.last_seen_at) <= 300,
        do: {latest.name, seen_ago(latest.last_seen_at, now)},
        else: nil

    assigns = assign(assigns, recent: recent)

    ~H"""
    <%= cond do %>
      <% @connector.count == 0 -> %>
        No connector yet.<%= if @own? do %>
          Make one under <.link
            navigate={~p"/settings/tokens"}
            class="text-primary underline"
          >Connectors and tokens</.link>.
        <% end %>
      <% @recent != nil -> %>
        <% {name, ago} = @recent %> Connector: {name}, seen {ago}
      <% true -> %>
        No connector seen in the last 5 minutes
    <% end %>
    """
  end

  defp seen_ago(at, now) do
    seconds = max(DateTime.diff(now, at), 0)

    if seconds < 60 do
      "just now"
    else
      m = div(seconds, 60)
      "#{m} #{if m == 1, do: "minute", else: "minutes"} ago"
    end
  end

  defp alert_agent?(%{assigns: %{alert_hook: %{}}}, _id), do: true

  defp alert_agent?(%{assigns: %{alert_hooks: hooks}}, id) when is_map(hooks) do
    case Techat.Accounts.parse_id(id) do
      {:ok, int_id} -> Map.has_key?(hooks, int_id)
      _ -> false
    end
  end

  defp alert_agent?(_socket, _id), do: false

  # Why each chosen file was refused as it was chosen (its size, an HEIC).
  defp photo_entry_errors(upload) do
    for entry <- upload.entries, error <- upload_errors(upload, entry), uniq: true do
      if error == :too_large, do: :photo_too_large, else: error
    end
  end

  defp photo_refusal(:photo_too_large),
    do: "Photo is over #{Uploads.max_photo_mb()} MB. Try a smaller image."

  defp photo_refusal(:photo_gif), do: "A GIF cannot be a photo. Use a PNG, JPEG or WebP image."

  defp photo_refusal(:heic), do: TechatWeb.UploadComponents.heic_refusal()

  defp photo_refusal(:photo_not_image),
    do: "This file is not a PNG, JPEG or WebP image. Choose one of those."

  defp photo_refusal(_), do: "The photo could not be saved. Try again."
end
