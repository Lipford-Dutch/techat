defmodule TechatWeb.WorkLive do
  @moduledoc """
  The Work page: the work requests you asked for and those for your
  agents, organized into three tabs with counts: Open (queued and started,
  the default), Failed, and Done (finished and cancelled, paged 50 at a
  time with "Load older"). The active tab and optional agent filter live
  in the URL (`/work?tab=failed&agent=5`) so reloads and Back keep them.
  Failed rows offer Retry to anyone allowed to ask that agent; open rows
  offer Cancel to the requester and owner. Updates live as requests change.
  """
  use TechatWeb, :live_view

  alias Techat.Work
  alias Techat.Work.Request
  alias TechatWeb.{Times, WorkComponents}

  @tabs [
    {"open", "Open", :open},
    {"failed", "Failed", :failed},
    {"done", "Done", :done}
  ]

  @impl true
  def mount(_params, _session, socket) do
    {zone, clock} =
      if connected?(socket),
        do: Times.from_connect_params(get_connect_params(socket)),
        else: Times.from_connect_params(nil)

    {:ok,
     socket
     |> assign(page_title: "Work", zone: zone, clock: clock, work_listener: true)
     |> assign(
       tab: "open",
       filter_agent: nil,
       counts: %{open: 0, failed: 0, done: 0},
       shown: Work.done_page_size(),
       requests: [],
       more?: false
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    tab = parse_tab(params["tab"])
    filter_agent = Work.filter_agent(socket.assigns.current_scope, params["agent"])

    reset_shown? =
      tab != socket.assigns.tab or
        (filter_agent && filter_agent.id) !=
          (socket.assigns.filter_agent && socket.assigns.filter_agent.id)

    shown = if reset_shown?, do: Work.done_page_size(), else: socket.assigns.shown

    {:noreply,
     socket
     |> assign(tab: tab, filter_agent: filter_agent, shown: shown)
     |> load()}
  end

  defp parse_tab("failed"), do: "failed"
  defp parse_tab("done"), do: "done"
  defp parse_tab(_), do: "open"

  defp load(socket) do
    scope = socket.assigns.current_scope
    agent_id = socket.assigns.filter_agent && socket.assigns.filter_agent.id
    counts = Work.tab_counts(scope, agent_id: agent_id)

    opts =
      if socket.assigns.tab == "done",
        do: [agent_id: agent_id, limit: socket.assigns.shown],
        else: [agent_id: agent_id]

    {requests, more?} = Work.list_tab(scope, socket.assigns.tab, opts)
    assign(socket, counts: counts, requests: requests, more?: more?)
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :tabs, @tabs)

    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rooms={@sidebar_rooms}
      threads_unread={@sidebar_threads_unread}
      sidebar={@sidebar}
      presence={@presence}
      update_ready={@update_ready?}
      current_page={:work}
    >
      <:header>
        <h1 class="text-title font-semibold">Work</h1>
      </:header>

      <div
        :if={@filter_agent}
        id="work-agent-filter"
        class="flex flex-wrap items-center justify-between gap-2 rounded-md border border-line bg-base-200 px-3 py-2 text-meta font-medium"
      >
        <span class="inline-flex flex-wrap items-center gap-1.5 text-ink-muted">
          Showing work for
          <.member_name member={@filter_agent} class="font-semibold text-base-content" />
        </span>
        <.link
          id="work-clear-agent"
          patch={tab_path(@tab, nil)}
          class="text-primary underline"
        >
          Show all
        </.link>
      </div>

      <nav
        id="work-tabs"
        aria-label="Work status"
        class="flex flex-wrap gap-1 border-b border-line"
      >
        <.link
          :for={{key, label, count_key} <- @tabs}
          id={"work-tab-#{key}"}
          patch={tab_path(key, @filter_agent)}
          aria-current={if @tab == key, do: "page"}
          class={[
            "inline-flex items-center gap-1.5 border-b-2 px-3 py-2 text-body transition-colors",
            if(@tab == key,
              do: "border-primary font-semibold text-base-content",
              else: "border-transparent text-ink-muted hover:text-base-content"
            )
          ]}
        >
          <span>{label}</span>
          <span class="text-meta font-medium tabular-nums text-ink-muted">
            ({Map.get(@counts, count_key, 0)})
          </span>
        </.link>
      </nav>

      <p :if={@requests == []} id="no-work" class="text-body text-ink-muted">
        {empty_message(@tab)}
        <%= if @sidebar.agents == [] and @current_scope.member.role != "guest" do %>
          <.link id="no-work-add-agent" navigate={~p"/agents?add=1"} class="text-primary underline">Add an agent</.link>
          to ask one to start work.
        <% end %>
      </p>

      <ol
        :if={@requests != []}
        id="work-requests"
        class="divide-y divide-line"
        aria-label="Work requests"
      >
        <li :for={r <- @requests} id={"work-#{r.id}"} class="grid grid-cols-1 gap-1 py-3">
          <p><WorkComponents.state r={r} zone={@zone} clock={@clock} /></p>
          <p class="text-body break-words">{r.title}</p>
          <div class="flex flex-wrap items-baseline gap-x-2 text-meta font-medium text-ink-muted">
            <.member_name member={r.agent} class="text-meta font-semibold text-base-content" />
            <span class="min-w-0 max-w-full truncate" title={r.requester.name}>
              asked by {r.requester.name}
            </span>
            <span class="min-w-0 max-w-full truncate" title={r.room.name}>in {r.room.name}</span>
            <time
              datetime={Times.iso(r.inserted_at)}
              title={Times.full(r.inserted_at, @zone, @clock)}
            >
              {Times.short(r.inserted_at, @zone, @clock)}
            </time>
            <span :if={duration = ran_for(r)} class="tabular-nums">
              {duration}
            </span>
          </div>
          <div class="flex flex-wrap gap-2">
            <.link
              id={"work-open-#{r.id}"}
              navigate={~p"/rooms/#{r.room.slug}/threads/#{r.thread_id}"}
              class="btn btn-ghost btn-xs"
            >
              Open thread
            </.link>
            <button
              :if={Request.open?(r) and can_cancel?(r, @current_scope.member.id)}
              id={"work-cancel-#{r.id}"}
              type="button"
              class="btn btn-ghost btn-xs"
              phx-click="cancel_work"
              phx-value-id={r.id}
              data-confirm="Cancel this work request? A session already running is stopped."
            >
              Cancel
            </button>
            <button
              :if={r.status == "failed" and can_retry?(r, @current_scope)}
              id={"work-retry-#{r.id}"}
              type="button"
              class="btn btn-ghost btn-xs"
              phx-click="retry_work"
              phx-value-id={r.id}
            >
              Retry
            </button>
          </div>
        </li>
      </ol>

      <p :if={@more?} class="text-center">
        <button
          id="load-older-work"
          type="button"
          class="btn btn-ghost btn-sm border border-line"
          phx-click="load_older"
        >
          Load older
        </button>
      </p>
    </Layouts.app>
    """
  end

  defp tab_path(tab, filter_agent) do
    params =
      []
      |> then(fn p -> if tab == "open", do: p, else: [{"tab", tab} | p] end)
      |> then(fn p ->
        if filter_agent, do: [{"agent", Integer.to_string(filter_agent.id)} | p], else: p
      end)
      |> Enum.reverse()

    case params do
      [] -> ~p"/work"
      params -> ~p"/work?#{params}"
    end
  end

  defp empty_message("open"), do: "Nothing is running or queued."
  defp empty_message("failed"), do: "Nothing has failed."
  defp empty_message("done"), do: "Nothing has finished yet."

  defp ran_for(%Request{status: status, started_at: %DateTime{} = s, ended_at: %DateTime{} = e})
       when status in ["finished", "failed", "cancelled"] do
    seconds = max(DateTime.diff(e, s), 0)

    cond do
      seconds < 60 ->
        "ran #{seconds} #{if seconds == 1, do: "second", else: "seconds"}"

      seconds < 3600 ->
        m = div(seconds, 60)
        "ran #{m} #{if m == 1, do: "minute", else: "minutes"}"

      true ->
        h = div(seconds, 3600)
        m = div(rem(seconds, 3600), 60)

        if m == 0 do
          "ran #{h} #{if h == 1, do: "hour", else: "hours"}"
        else
          "ran #{h} #{if h == 1, do: "hour", else: "hours"} #{m} #{if m == 1, do: "minute", else: "minutes"}"
        end
    end
  end

  defp ran_for(_request), do: nil

  defp can_cancel?(r, me), do: r.requester_id == me or r.agent.owner_id == me

  defp can_retry?(r, scope),
    do: is_nil(r.agent.deactivated_at) and Work.may_start?(scope, r.agent)

  @impl true
  def handle_event("cancel_work", %{"id" => id}, socket) do
    case Work.cancel(socket.assigns.current_scope, id) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, "Work request cancelled.") |> load()}

      {:error, :closed} ->
        {:noreply, put_flash(socket, :error, "That work request already ended.")}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  def handle_event("retry_work", %{"id" => id}, socket) do
    case Work.retry(socket.assigns.current_scope, id) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, "Work request queued.") |> load()}

      {:error, :not_failed} ->
        {:noreply, put_flash(socket, :error, "Only a failed work request can be retried.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, WorkComponents.refusal(reason))}
    end
  end

  def handle_event("load_older", _params, %{assigns: %{more?: true}} = socket) do
    {:noreply,
     socket
     |> assign(:shown, socket.assigns.shown + Work.done_page_size())
     |> load()}
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # A request was made or changed: the page reads its list again.
  @impl true
  def handle_info({:work_changed, _id}, socket), do: {:noreply, load(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}
end
