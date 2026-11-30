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
    page =
      case Integer.parse(params["page"] || "1") do
        {page, ""} when page > 0 and page < 100_000 -> page
        _ -> 1
      end

    {:noreply, socket |> assign(page: page) |> load()}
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
    >
      <div class="flex flex-wrap items-center justify-between gap-2">
        <h1 class="text-title font-semibold">Browse rooms</h1>
        <.link navigate={~p"/rooms/new"} class="btn btn-primary btn-sm">New room</.link>
      </div>

      <section aria-labelledby="open-rooms-heading" class="space-y-2">
        <h2 id="open-rooms-heading" class="text-author font-semibold">Open rooms</h2>
        <p :if={@rooms == []} class="text-body text-ink-muted">There are no open rooms yet.</p>
        <ul id="open-rooms" class="divide-y divide-line">
          <li :for={room <- @rooms} id={"open-room-#{room.id}"} class="flex items-center gap-3 py-3">
            <.link
              navigate={~p"/rooms/#{room.slug}"}
              class="min-w-0 flex-1 truncate text-body link link-hover"
            >
              # {room.name}
            </.link>
            <%= if MapSet.member?(@joined, room.id) do %>
              <button type="button" class="btn btn-sm" phx-click="leave" phx-value-id={room.id}>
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
        <nav :if={@page > 1 or @more?} aria-label="Pages" class="flex gap-2">
          <.link :if={@page > 1} patch={~p"/rooms?page=#{@page - 1}"} class="btn btn-sm">
            Previous page
          </.link>
          <.link :if={@more?} patch={~p"/rooms?page=#{@page + 1}"} class="btn btn-sm">
            Next page
          </.link>
        </nav>
      </section>

      <section :if={@archived != []} aria-labelledby="archived-heading" class="space-y-2">
        <h2 id="archived-heading" class="text-author font-semibold">Archived rooms</h2>
        <p class="text-meta font-medium text-ink-muted">
          Read-only. The room's creator or the owner can unarchive one from its settings.
        </p>
        <ul id="archived-rooms" class="divide-y divide-line">
          <li :for={room <- @archived} id={"archived-room-#{room.id}"} class="py-3">
            <.link navigate={~p"/rooms/#{room.slug}"} class="text-body link link-hover">
              {room.name}
            </.link>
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
      {:ok, room} -> {:noreply, socket |> load() |> put_flash(:info, "You left #{room.name}.")}
      {:error, _} -> {:noreply, load(socket)}
    end
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}
end
