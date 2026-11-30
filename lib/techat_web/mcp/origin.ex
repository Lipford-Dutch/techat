defmodule TechatWeb.Mcp.Origin do
  @moduledoc """
  Plug for `/mcp`: a request carrying an `Origin` header must come from the
  app's own host (the host in the endpoint's `url` config), or it is
  refused with 403. The MCP specification asks this of HTTP servers, so a
  web page on another site cannot reach the endpoint through someone's
  browser. Agents send no `Origin`, so they pass.
  """
  @behaviour Plug

  import Plug.Conn

  alias TechatWeb.Mcp.Protocol

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    case get_req_header(conn, "origin") do
      [] ->
        conn

      [origin] ->
        if own?(origin), do: conn, else: refuse(conn)

      _several ->
        refuse(conn)
    end
  end

  defp own?(origin) do
    case URI.new(origin) do
      {:ok, %URI{scheme: scheme, host: host}}
      when scheme in ["http", "https"] and is_binary(host) ->
        String.downcase(host) == String.downcase(TechatWeb.Endpoint.host())

      _ ->
        false
    end
  end

  defp refuse(conn) do
    {status, body} = Protocol.refusal(403, "This Origin may not use the MCP endpoint.")

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(body))
    |> halt()
  end
end
