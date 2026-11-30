defmodule TechatWeb.Api.Guard do
  @moduledoc """
  The first plug of the endpoint. For a path under `/api` or `/mcp` it sets
  the response format to JSON before anything else runs, so every error
  for those paths, raised by any plug, the router or a controller (a 500 in
  production included), is rendered by `TechatWeb.ErrorJSON` in the API's
  error shape and never as an HTML page. It also reads the query string and
  the path once, here: one that is not valid (invalid UTF-8, a malformed
  percent-escape) answers a JSON 400 before any later plug can trip on it.
  Other paths pass untouched.
  """
  @behaviour Plug

  alias TechatWeb.Api.Errors

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%Plug.Conn{path_info: [top | _]} = conn, _opts) when top in ["api", "mcp"] do
    conn = Phoenix.Controller.put_format(conn, "json")

    try do
      conn = Plug.Conn.fetch_query_params(conn)

      if decodable_path?(conn),
        do: conn,
        else: Errors.bad_request(conn, "The address is not valid. Check its percent-escapes.")
    rescue
      Plug.Conn.InvalidQueryError ->
        Errors.bad_request(conn, "The query string is not valid. Send UTF-8, percent-escaped.")
    end
  end

  def call(conn, _opts), do: conn

  # The router decodes each path segment; one that does not decode would
  # raise there.
  defp decodable_path?(conn) do
    Enum.all?(conn.path_info, fn segment ->
      try do
        String.valid?(URI.decode(segment))
      rescue
        ArgumentError -> false
      end
    end)
  end
end
