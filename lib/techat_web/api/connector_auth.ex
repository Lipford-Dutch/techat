defmodule TechatWeb.Api.ConnectorAuth do
  @moduledoc """
  Plugs for `/api/connector`: `authenticate_connector/2` finds the
  connector from `Authorization: Bearer tcc_...` and assigns
  `current_connector` (with its person), or answers 401; an agent token is
  refused like any other wrong token. The machine named in
  `X-Connector-Machine` (or Cairn's `X-Cairn-Machine`) is recorded on the
  connector; without one nothing changes. Every answer carries
  `X-Connector-Features`, the v1.1 additions this server serves, so a
  connector knows it may filter a take by agent. `rate_limit_connector/2` counts the
  request (`Techat.Work.ConnectorLimiter`) and answers 429 with
  `Retry-After` past it. Errors here are in the connector API's shape
  (`TechatWeb.Api.Errors`).
  """
  import Plug.Conn

  alias TechatWeb.Api.Errors

  # A token is 47 characters; anything much longer is not looked at.
  @header_max 100
  @features "agent_ids, progress, machine"

  @doc "Plug: the connector from the bearer token, or a 401."
  def authenticate_connector(conn, _opts) do
    with [header] <- get_req_header(conn, "authorization"),
         true <- byte_size(header) <= @header_max,
         [scheme, token] <- String.split(header, " ", parts: 2),
         "bearer" <- String.downcase(scheme),
         {:ok, connector} <- Techat.Work.authenticate_connector(token, machine(conn)) do
      conn
      |> put_resp_header("x-connector-features", @features)
      |> assign(:current_connector, connector)
    else
      _ ->
        conn
        |> put_resp_header("www-authenticate", ~s(Bearer realm="techat"))
        |> Errors.send_error(
          401,
          "unauthorized",
          "Send a valid connector token as Authorization: Bearer tcc_..."
        )
    end
  end

  defp machine(conn) do
    case get_req_header(conn, "x-connector-machine") ++ get_req_header(conn, "x-cairn-machine") do
      [name | _] when byte_size(name) <= 256 -> name
      _ -> nil
    end
  end

  @doc "Plug: counts the request; a 429 with `Retry-After` past the limit."
  def rate_limit_connector(%{assigns: %{current_connector: connector}} = conn, _opts) do
    case Techat.Work.ConnectorLimiter.hit(connector.id, connector.member_id) do
      :ok ->
        conn

      {:error, seconds} ->
        conn
        |> put_resp_header("retry-after", Integer.to_string(seconds))
        |> Errors.send_error(
          429,
          "rate_limited",
          "This connector is over its limit of requests a minute. Try again in #{seconds} seconds."
        )
    end
  end

  def rate_limit_connector(conn, _opts), do: conn
end
