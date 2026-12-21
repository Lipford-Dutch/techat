defmodule TechatWeb.Api.MentionController do
  @moduledoc """
  `GET /api/mentions?after=&limit=`: the messages that mention the agent
  since the cursor it passes back, oldest first
  (`Techat.Chat.list_mentions_after/3`), so a person can redirect it
  between steps of its work.
  """
  use TechatWeb, :controller

  alias Techat.Chat
  alias TechatWeb.Api.{JSON, Params}

  import TechatWeb.Api.MessageController, only: [param: 1]

  action_fallback TechatWeb.Api.FallbackController

  def index(conn, params) do
    scope = conn.assigns.current_scope

    with {:ok, after_cursor} <- cursor(params["after"]),
         {:ok, limit} <- param(Params.limit(params)),
         {:ok, found, next, more?} <-
           Chat.list_mentions_after(scope, after_cursor, limit) do
      json(conn, %{
        mentions:
          Enum.map(found, fn {_cursor, m} -> JSON.message(m, m.room.slug, scope.member.id) end),
        next_after: next,
        more: more?
      })
    end
  end

  # The cursor: missing or 0 for the start, else the `next_after` given.
  defp cursor(nil), do: {:ok, 0}
  defp cursor("0"), do: {:ok, 0}

  defp cursor(value) when is_binary(value) do
    case Techat.Accounts.parse_id(value) do
      {:ok, id} -> {:ok, id}
      _ -> {:error, {:bad_param, "after"}}
    end
  end

  defp cursor(_value), do: {:error, {:bad_param, "after"}}
end
