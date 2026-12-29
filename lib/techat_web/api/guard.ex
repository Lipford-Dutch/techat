defmodule TechatWeb.Api.Guard do
  @moduledoc """
  The first plug of the endpoint. For a path under `/api` or `/mcp` it sets
  the response format to JSON before anything else runs, so every error
  for those paths, raised by any plug, the router or a controller (a 500 in
  production included), is rendered by `TechatWeb.ErrorJSON` in the API's
  error shape and never as an HTML page. It also reads the query string and
  the path once, here: one that is not valid (invalid UTF-8, a malformed
  percent-escape) answers a JSON 400 before any later plug can trip on it,
  after a 401 when the request's token is missing or wrong for the path.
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
        else: refuse(conn, "The address is not valid. Check its percent-escapes.")
    rescue
      Plug.Conn.InvalidQueryError ->
        refuse(conn, "The query string is not valid. Send UTF-8, percent-escaped.")
    end
  end

  def call(conn, _opts), do: conn

  # A malformed request is answered as the route would: 401 first when the
  # token is missing or wrong for that path (a connector token under
  # `/api/connector`, an agent token or personal access token elsewhere), then the 400.
  # A signed file address takes no token, so it gets the 400 as it is.
  defp refuse(conn, message) do
    cond do
      signed_address?(conn) ->
        conn
        |> Plug.Conn.put_resp_header("referrer-policy", "no-referrer")
        |> Errors.bad_request(message)

      token_ok?(conn) ->
        Errors.bad_request(conn, message)

      true ->
        conn
        |> Plug.Conn.put_resp_header("www-authenticate", ~s(Bearer realm="techat"))
        |> Errors.send_error(401, "unauthorized", "Send a valid token as Authorization: Bearer.")
    end
  end

  # The router's `:api_file_address` routes.
  defp signed_address?(%{path_info: ["api", "files", _, kind]}),
    do: kind in ["download", "thumbnail"]

  defp signed_address?(_conn), do: false

  defp token_ok?(conn) do
    with [header] <- Plug.Conn.get_req_header(conn, "authorization"),
         true <- byte_size(header) <= 100,
         [scheme, token] <- String.split(header, " ", parts: 2),
         "bearer" <- String.downcase(scheme) do
      case conn.path_info do
        ["api", "connector" | _] -> match?({:ok, _}, Techat.Work.authenticate_connector(token))
        _ -> match?({:ok, _}, TechatWeb.Api.AgentAuth.authenticate_token(token))
      end
    else
      _ -> false
    end
  end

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
