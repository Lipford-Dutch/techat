defmodule Techat.Bearer do
  @moduledoc """
  The token in an `Authorization: Bearer <token>` header, for every route
  that takes one: the API and MCP (`TechatWeb.Api.AgentAuth`), the
  connector routes (`TechatWeb.Api.ConnectorAuth`), room alerts
  (`Techat.RoomAlerts`) and Link v1 (`Techat.Link`). The scheme is
  case-insensitive and is followed by one or more spaces (RFC 7235's
  `1*SP`); the token is everything after them, with no space in it.
  """

  @doc "`{:ok, token}`, or `:error` for any other header."
  def token(header) when is_binary(header) do
    with [scheme, rest] <- String.split(header, " ", parts: 2),
         "bearer" <- String.downcase(scheme),
         token = String.trim_leading(rest, " "),
         true <- token != "" and not String.contains?(token, " ") do
      {:ok, token}
    else
      _ -> :error
    end
  end

  def token(_header), do: :error
end
