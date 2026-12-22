defmodule TechatWeb.Api.Parsers do
  @moduledoc """
  Reads request bodies, in place of a plain `Plug.Parsers` in the endpoint.
  Pages get the parsers Phoenix generates. Under `/api` only JSON is read,
  a body over 64 KB is refused before any of it is parsed (by its
  `Content-Length`, and while reading when there is none), and a malformed
  body answers a JSON 400 rather than an exception. The path and query
  string were checked first, by `TechatWeb.Api.Guard`. `/mcp` and
  `POST /api/rooms/:room/files` are left unread for their controllers.
  """
  @behaviour Plug

  alias TechatWeb.Api.Errors

  @max_body 65_536

  @doc "The largest body `/api` reads, in bytes."
  def max_body, do: @max_body

  @impl true
  def init(_opts) do
    %{
      pages:
        Plug.Parsers.init(
          parsers: [:urlencoded, :multipart, :json],
          pass: ["*/*"],
          json_decoder: Phoenix.json_library()
        ),
      api:
        Plug.Parsers.init(
          parsers: [:json],
          pass: ["*/*"],
          json_decoder: Phoenix.json_library(),
          length: @max_body
        )
    }
  end

  @impl true
  def call(%Plug.Conn{path_info: ["api", "link" | _]} = conn, _opts), do: conn

  # Attaching files reads its own multipart body (`TechatWeb.Api.Multipart`),
  # after the token is checked, with the page's file limits.
  def call(%Plug.Conn{method: "POST", path_info: ["api", "rooms", _, "files"]} = conn, _opts),
    do: conn

  def call(%Plug.Conn{path_info: ["api" | _]} = conn, opts) do
    # TechatWeb.Api.Guard has set the format and checked the path and query.
    if too_long?(conn), do: too_large(conn), else: Plug.Parsers.call(conn, opts.api)
  rescue
    Plug.Parsers.RequestTooLargeError ->
      too_large(conn)

    _ in [Plug.Parsers.ParseError, Plug.Parsers.BadEncodingError, Plug.Conn.InvalidQueryError] ->
      Errors.bad_request(conn, "The request body or query string is not valid. Send JSON.")
  end

  # `/mcp` reads its own body (`TechatWeb.Mcp.Controller`), after the token
  # is checked, so it can answer every malformed body in JSON-RPC.
  def call(%Plug.Conn{path_info: ["mcp" | _]} = conn, _opts),
    do: Phoenix.Controller.put_format(conn, "json")

  # Inbound room alerts read their raw body (`TechatWeb.RoomAlertController`)
  # to check its signature over the exact bytes.
  def call(%Plug.Conn{path_info: ["hooks" | _]} = conn, _opts), do: conn

  # The service worker's push renewal has no CSRF token, so it is read only
  # as JSON, which another site cannot send without a preflight; any other
  # body is left unread and `TechatWeb.PushController` answers 415.
  def call(%Plug.Conn{path_info: ["push", "renew"]} = conn, opts) do
    if TechatWeb.PushController.json?(conn),
      do: Plug.Parsers.call(conn, opts.api),
      else: conn
  rescue
    _ in [
      Plug.Parsers.ParseError,
      Plug.Parsers.BadEncodingError,
      Plug.Parsers.RequestTooLargeError
    ] ->
      conn |> Plug.Conn.send_resp(400, "") |> Plug.Conn.halt()
  end

  def call(conn, opts), do: Plug.Parsers.call(conn, opts.pages)

  defp too_large(conn),
    do: Errors.send_error(conn, 413, "too_large", "The body is over 64 KB. Send less.")

  defp too_long?(conn) do
    case Plug.Conn.get_req_header(conn, "content-length") do
      [value | _] ->
        case Integer.parse(value) do
          {n, ""} -> n > @max_body
          _ -> true
        end

      [] ->
        false
    end
  end
end
