defmodule TechatWeb.Api.RoomController do
  @moduledoc "`GET /api/rooms`: the rooms the agent is in."
  use TechatWeb, :controller

  alias TechatWeb.Api.JSON

  def index(conn, _params) do
    rooms = Techat.Chat.list_my_rooms(conn.assigns.current_scope)
    json(conn, %{rooms: Enum.map(rooms, &JSON.room/1)})
  end
end
