defmodule TechatWeb.WorkLive do
  @moduledoc """
  The Work page: the work requests you asked for and those for your
  agents, newest first, 30 a page, each with its state line, the room,
  when it was asked, its title and a link to its thread. Whoever asked and
  the agent's owner can cancel one that is queued or started. It updates
  live as requests change.
  """
  use TechatWeb, :live_view

  alias Techat.Work
  alias TechatWeb.{FormParams, Times, WorkComponents}

  @impl true
  def mount(_params, _session, socket) do
    {zone, clock} =
      if connected?(socket),
        do: Times.from_connect_params(get_connect_params(socket)),
        else: Times.from_connect_params(nil)

    {:ok,
     socket
     |> assign(page_title: "Work", zone: zone, clock: clock, work_listener: true)
     |> assign(page: 1, requests: [], more?: false)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply, socket |> assign(page: FormParams.page(params)) |> load()}
  end

  defp load(socket) do
    {requests, more?} = Work.list_requests(socket.assigns.current_scope, socket.assigns.page)
    assign(socket, requests: requests, more?: more?)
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
      current_page={:work}
    >
      <:header>
        <h1 class="text-title font-semibold">Work</h1>
      </:header>
      <p :if={@requests == [] and @page == 1} id="no-work" class="text-body text-ink-muted">
        No work requests yet. To ask an agent to start, mention it in a room and choose
        "Ask to start" beside Send, or use "Ask to start" on a message. Requests for your
        agents show here too.
      </p>
      <ol id="work-requests" class="divide-y divide-line" aria-label="Work requests">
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
              :if={Techat.Work.Request.open?(r) and can_cancel?(r, @current_scope.member.id)}
              id={"work-cancel-#{r.id}"}
              type="button"
              class="btn btn-ghost btn-xs"
              phx-click="cancel_work"
              phx-value-id={r.id}
              data-confirm="Cancel this work request? A session already running is stopped."
            >
              Cancel
            </button>
          </div>
        </li>
      </ol>
      <.pagination
        prev_patch={if @page > 1, do: ~p"/work?page=#{@page - 1}"}
        next_patch={if @more?, do: ~p"/work?page=#{@page + 1}"}
        prev_label="Newer requests"
        next_label="Older requests"
      />
    </Layouts.app>
    """
  end

  defp can_cancel?(r, me), do: r.requester_id == me or r.agent.owner_id == me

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

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # A request was made or changed: the page reads its list again.
  @impl true
  def handle_info({:work_changed, _id}, socket), do: {:noreply, load(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}
end
