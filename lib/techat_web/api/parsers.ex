defmodule TechatWeb.Api.Parsers do
  @moduledoc """
  Reads request bodies, in place of a plain `Plug.Parsers` in the endpoint.
  Pages get the parsers Phoenix generates. Under `/api` only JSON is read,
  a body over 64 KB is refused before any of it is parsed (by its
  `Content-Length`, and while reading when there is none), and everything
  malformed (bad JSON, a bad query string, a path that does not decode)
  answers a JSON 400 rather than an exception, so no `/api` request ever
  gets an HTML page.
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
  def call(%Plug.Conn{path_info: ["api" | _]} = conn, opts) do
    conn = Phoenix.Controller.put_format(conn, "json")

    cond do
      not decodable_path?(conn) -> Errors.bad_request(conn)
      too_long?(conn) -> too_large(conn)
      true -> Plug.Parsers.call(conn, opts.api)
    end
  rescue
    Plug.Parsers.RequestTooLargeError ->
      too_large(conn)

    _ in [Plug.Parsers.ParseError, Plug.Parsers.BadEncodingError, Plug.Conn.InvalidQueryError] ->
      Errors.bad_request(conn, "The request body or query string is not valid. Send JSON.")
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

  # The router decodes each path segment; one that does not decode would
  # raise there.
  defp decodable_path?(conn) do
    Enum.all?(conn.path_info, fn segment ->
      try do
        URI.decode(segment)
        true
      rescue
        ArgumentError -> false
      end
    end)
  end
end
