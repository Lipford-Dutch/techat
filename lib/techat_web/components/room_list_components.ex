defmodule TechatWeb.RoomListComponents do
  @moduledoc """
  The room list in the sidebar: the member's rooms by name, the current one
  on `surface-300`, private rooms with a lock icon and a text alternative.
  Names are in `ink-muted`; the current room and a room with unread
  messages (a key in `counts`) in `ink`, the unread one in `author` weight
  (`.room` and `.room--unread` in `docs/design/components-reference.css`). Plug-in point: `<:badge :let={room}>` puts something beside a
  room's name (the unread count).
  """
  use Phoenix.Component
  use TechatWeb, :verified_routes

  import TechatWeb.CoreComponents, only: [icon: 1]

  attr :rooms, :list, required: true
  attr :current_room_id, :integer, default: nil
  attr :counts, :map, default: %{}, doc: "unread counts by room id"
  slot :badge, doc: "beside a room's name; receives the room"

  def room_list(assigns) do
    ~H"""
    <ul id="room-list" class="mt-1 space-y-0.5">
      <li :if={@rooms == []} class="px-2 py-1 text-meta font-medium text-ink-muted">
        You are in no rooms yet.
      </li>
      <li :for={room <- @rooms} id={"room-link-#{room.id}"}>
        <.link
          navigate={~p"/rooms/#{room.slug}"}
          class={[
            "flex items-center gap-2 rounded-md px-2 py-1.5 text-body text-ink-muted hover:bg-base-300 hover:text-base-content",
            room.id == @current_room_id && "bg-base-300 text-base-content",
            Map.has_key?(@counts, room.id) && "font-semibold text-base-content"
          ]}
          aria-current={if room.id == @current_room_id, do: "page"}
        >
          <span
            class="inline-flex size-4 shrink-0 items-center justify-center text-ink-muted"
            aria-hidden={room.kind != "private"}
          >
            <%= if room.kind == "private" do %>
              <.icon name="hero-lock-closed-micro" class="size-4" />
              <span class="sr-only">Private room:</span>
            <% else %>
              #
            <% end %>
          </span>
          <span class="min-w-0 flex-1 truncate">{room.name}</span>
          {render_slot(@badge, room)}
        </.link>
      </li>
    </ul>
    """
  end
end
