defmodule TechatWeb.BrowseRoomsLive do
  @moduledoc """
  "Browse rooms": every open room, a page at a time, to join or leave, and
  the archived rooms the member may still read. Private rooms are never
  listed here.
  """
  use TechatWeb, :live_view

  alias Techat.Chat

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: "Browse rooms")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply, socket |> assign(page: TechatWeb.FormParams.page(params)) |> load()}
  end

  defp load(socket) do
    scope = socket.assigns.current_scope
    {rooms, joined, more?} = Chat.list_open_rooms(scope, socket.assigns.page)

    assign(socket,
      rooms: rooms,
      joined: joined,
      more?: more?,
      archived: Chat.list_archived_rooms(scope)
    )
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
    >
      <:header>
        <h1 class="text-title font-semibold">Browse rooms</h1>
        <.link navigate={~p"/rooms/new"} class="btn btn-primary btn-sm shrink-0">New room</.link>
      </:header>

      <section aria-labelledby="open-rooms-heading" class="space-y-2">
        <h2 id="open-rooms-heading" class="text-author font-semibold">Open rooms</h2>
        <p :if={@rooms == []} class="text-body text-ink-muted">There are no open rooms yet.</p>
        <ul id="open-rooms" class="divide-y divide-line">
          <li :for={room <- @rooms} id={"open-room-#{room.id}"} class="flex items-center gap-3 py-3">
            <div class="min-w-0 flex-1">
              <.link
                navigate={~p"/rooms/#{room.slug}"}
                class="block truncate text-body link link-hover pointer-coarse:py-2"
              >
                # {room.name}
              </.link>
              <p
                :if={room.topic}
                class="truncate text-meta font-medium text-ink-muted"
                title={room.topic}
              >
                {room.topic}
              </p>
            </div>
            <%= if MapSet.member?(@joined, room.id) do %>
              <button
                type="button"
                class="btn btn-sm"
                phx-click="leave"
                phx-value-id={room.id}
                data-confirm="Leave this room?"
              >
                Leave
              </button>
            <% else %>
              <button
                type="button"
                class="btn btn-primary btn-sm"
                phx-click="join"
                phx-value-id={room.id}
              >
                Join
              </button>
            <% end %>
          </li>
        </ul>
        <.pagination
          prev_patch={if @page > 1, do: ~p"/rooms?page=#{@page - 1}"}
          next_patch={if @more?, do: ~p"/rooms?page=#{@page + 1}"}
        />
      </section>

      <section :if={@archived != []} aria-labelledby="archived-heading" class="space-y-2">
        <h2 id="archived-heading" class="text-author font-semibold">Archived rooms</h2>
        <p class="text-meta font-medium text-ink-muted">
          Read-only. The room's creator or the owner can unarchive one from its settings.
        </p>
        <ul id="archived-rooms" class="divide-y divide-line">
          <li :for={room <- @archived} id={"archived-room-#{room.id}"} class="py-3">
            <.link
              navigate={~p"/rooms/#{room.slug}"}
              class="inline-block max-w-full truncate text-body link link-hover pointer-coarse:py-2"
            >
              {room.name}
            </.link>
            <p
              :if={room.topic}
              class="truncate text-meta font-medium text-ink-muted"
              title={room.topic}
            >
              {room.topic}
            </p>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end

  @impl true
  def handle_event("join", %{"id" => id}, socket) do
    case Chat.join_room(socket.assigns.current_scope, id) do
      {:ok, room} ->
        {:noreply, socket |> load() |> put_flash(:info, "You joined #{room.name}.")}

      {:error, _} ->
        {:noreply, socket |> load() |> put_flash(:error, "That room cannot be joined now.")}
    end
  end

  def handle_event("leave", %{"id" => id}, socket) do
    case Chat.leave_room(socket.assigns.current_scope, id) do
      {:ok, room} ->
        {:noreply, socket |> load() |> put_flash(:info, "You left #{room.name}.")}

      {:error, :last_member} ->
        {:noreply,
         socket
         |> load()
         |> put_flash(:error, "You are the last member. Archive the room instead of leaving it.")}

      {:error, _} ->
        {:noreply,
         socket
         |> load()
         |> put_flash(:error, "Could not leave that room. Reload the page and try again.")}
    end
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}
end
