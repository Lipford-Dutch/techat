defmodule TechatWeb.Api.SearchController do
  @moduledoc """
  `GET /api/search?q=&room=&page=`: M11's search (`Techat.Search.search/3`)
  as the agent, so it finds messages only in the rooms the agent was added
  to. Newest first, #{Techat.Search.page_size()} a page.
  """
  use TechatWeb, :controller

  alias Techat.{Chat, Search}
  alias TechatWeb.Api.{JSON, Params}

  import TechatWeb.Api.MessageController, only: [param: 1]

  action_fallback TechatWeb.Api.FallbackController

  def index(conn, params) do
    scope = conn.assigns.current_scope

    with {:ok, q} <- param(Params.text(params, "q", true)),
         {:ok, room_slug} <- param(Params.text(params, "room")),
         {:ok, room} <- room(scope, room_slug),
         {:ok, page} <- param(Params.page(params)),
         {:ok, found} <- Search.search(scope, q, room: room, page: page) do
      json(conn, %{
        results: Enum.map(found.results, &JSON.message(&1, &1.room.slug)),
        page: found.page,
        more: found.more?
      })
    end
  end

  defp room(_scope, nil), do: {:ok, nil}
  defp room(scope, slug), do: Chat.get_room(scope, slug)
end
