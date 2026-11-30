defmodule TechatWeb.RoomListComponents do
  @moduledoc """
  The room list in the sidebar: the member's rooms by name, the current one
  on `surface-300`, private rooms with a lock icon and a text alternative.
  Plug-in point: `<:badge :let={room}>` puts something beside a room's name
  (the unread count in M3).
  """
  use Phoenix.Component
  use TechatWeb, :verified_routes

  import TechatWeb.CoreComponents, only: [icon: 1]

  attr :rooms, :list, required: true
  attr :current_room_id, :integer, default: nil
  slot :badge, doc: "beside a room's name; receives the room"

  def room_list(assigns) do
    ~H"""
    <ul id="room-list" class="mt-2 space-y-0.5">
      <li :if={@rooms == []} class="px-2 text-meta font-medium text-ink-muted">
        You are in no rooms yet.
      </li>
      <li :for={room <- @rooms} id={"room-link-#{room.id}"}>
        <.link
          navigate={~p"/rooms/#{room.slug}"}
          class={[
            "flex items-center gap-2 rounded-md px-2 py-1.5 text-body hover:bg-base-300",
            room.id == @current_room_id && "bg-base-300 font-semibold"
          ]}
          aria-current={if room.id == @current_room_id, do: "page"}
        >
          <span class="w-4 shrink-0 text-ink-muted" aria-hidden={room.kind != "private"}>
            <%= if room.kind == "private" do %>
              <.icon name="hero-lock-closed-mini" class="size-4" />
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
