defmodule TechatWeb.Mcp.Origin do
  @moduledoc """
  Plug for `/mcp`: a request carrying an `Origin` header must come from an
  origin the live socket accepts (`TechatWeb.Origins`: scheme, host and
  port of the public address, its loopback spellings when it is this
  machine, or one in `TECHAT_ALLOWED_ORIGINS`), or it is refused with 403. The MCP specification asks this of HTTP servers, so a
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
        if TechatWeb.Origins.allowed?(origin), do: conn, else: refuse(conn)

      _several ->
        refuse(conn)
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
