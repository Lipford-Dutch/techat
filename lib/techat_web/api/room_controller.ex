defmodule TechatWeb.Api.RoomController do
  @moduledoc "`GET /api/rooms`, `/api/rooms/:room/pins`, and `/api/rooms/:room/members`."
  use TechatWeb, :controller

  alias Techat.Chat
  alias TechatWeb.Api.JSON

  action_fallback TechatWeb.Api.FallbackController

  def index(conn, _params) do
    rooms = Chat.list_my_rooms(conn.assigns.current_scope)
    json(conn, %{rooms: Enum.map(rooms, &JSON.room/1)})
  end

  @doc "`GET /api/rooms/:room/pins`: pinned messages in the room, newest pin first."
  def pins(conn, %{"room" => slug}) do
    scope = conn.assigns.current_scope

    with {:ok, room} <- Chat.get_room(scope, slug) do
      pins = Chat.list_pins(scope, room)
      json(conn, %{pins: Enum.map(pins, &JSON.message(&1, room.slug, scope.member.id))})
    end
  end

  @doc "`GET /api/rooms/:room/members`: active members in the room, never with email addresses."
  def members(conn, %{"room" => slug}) do
    scope = conn.assigns.current_scope

    with {:ok, room} <- Chat.get_room(scope, slug) do
      members = Chat.list_room_members(scope, room)
      json(conn, %{members: Enum.map(members, &JSON.member/1)})
    end
  end
end
