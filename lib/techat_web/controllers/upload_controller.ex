defmodule TechatWeb.UploadController do
  @moduledoc """
  Serves stored files: `GET /uploads/:id` for an attachment, to a signed-in
  member who may read its room (and `GET /uploads/:id/thumbnail` for an
  image's thumbnail, to the same people), and `GET /photos/:id` for a member's photo,
  to any signed-in member. Everyone else, and any id that does not name such
  a file, gets the same 404.

  An uploaded file must never run as a page of the chat, so every response
  says `nosniff` and carries a sandboxing content security policy. Only the
  four image types are served inline, with exactly their content types;
  anything else goes out as `application/octet-stream` and a download. No
  browser or proxy keeps a copy: who may read a file can change.
  """
  use TechatWeb, :controller

  alias Techat.Uploads

  def attachment(conn, %{"id" => id}), do: serve(conn, &Uploads.get_attachment/2, id)
  def photo(conn, %{"id" => id}), do: serve(conn, &Uploads.get_photo/2, id)

  @doc """
  `GET /uploads/:id/thumbnail`: an image attachment's thumbnail, to whoever
  may fetch the attachment itself, and the same 404 otherwise (or while it
  has none). Always `image/webp`, whatever the original was. The browser
  may keep a private copy but must ask again before each use (`no-cache`),
  with the stored name as a strong ETag: a 304 while access holds, a 404
  once it does not.
  """
  def thumbnail(conn, %{"id" => id}) do
    with scope when not is_nil(scope) <- conn.assigns.current_scope,
         {:ok, upload} <- Uploads.get_attachment(scope, id),
         path when is_binary(path) <- Uploads.thumbnail_path(upload),
         true <- File.regular?(path) do
      # Asked again on each use, so a member who leaves the room stops
      # seeing it; the stored name never changes, so a copy the browser
      # kept is confirmed with a 304 and no body.
      etag = ~s("#{upload.thumbnail_name}")
      conn = put_resp_header(conn, "cache-control", "private, no-cache")
      conn = put_resp_header(conn, "etag", etag)

      if not_modified?(conn, etag) do
        send_resp(conn, 304, "")
      else
        conn |> put_thumbnail_headers() |> send_file(200, path)
      end
    else
      _ -> not_found(conn)
    end
  end

  # Whether If-None-Match names `etag` (compared weakly, as RFC 9110 says
  # for this header) or is "*".
  defp not_modified?(conn, etag) do
    conn
    |> get_req_header("if-none-match")
    |> Enum.flat_map(&String.split(&1, ","))
    |> Enum.map(&(&1 |> String.trim() |> String.replace_prefix("W/", "")))
    |> Enum.any?(&(&1 == etag or &1 == "*"))
  end

  @doc false
  # What every thumbnail response says, here and in the API: a fixed type,
  # never one from the file, `nosniff` and a sandboxing policy.
  def put_thumbnail_headers(conn) do
    conn
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_header("content-security-policy", "sandbox; default-src 'none'")
    |> put_resp_header("content-disposition", "inline")
    |> put_resp_content_type("image/webp", nil)
  end

  defp serve(conn, fetch, id) do
    with scope when not is_nil(scope) <- conn.assigns.current_scope,
         {:ok, upload} <- fetch.(scope, id),
         path = Uploads.path(upload),
         true <- File.regular?(path) do
      {type, disposition} =
        if Uploads.image?(upload),
          do: {upload.content_type, "inline"},
          else: {"application/octet-stream", "attachment"}

      conn
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header("content-security-policy", "sandbox; default-src 'none'")
      |> put_resp_header(
        "content-disposition",
        content_disposition(disposition, upload.original_name)
      )
      |> put_resp_content_type(type, nil)
      |> send_file(200, path)
    else
      _ -> not_found(conn)
    end
  end

  defp not_found(conn) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type("text/plain")
    |> send_resp(404, "Not found")
  end

  @doc """
  A `Content-Disposition` value for a name a member gave: a plain ASCII
  fallback with anything risky replaced by `_`, and the exact name encoded
  as RFC 5987 `filename*`.
  """
  def content_disposition(disposition, name) do
    fallback =
      name
      |> String.normalize(:nfd)
      |> String.replace(~r/[^A-Za-z0-9 ._()+-]/u, "_")

    encoded = URI.encode(name, &URI.char_unreserved?/1)
    ~s(#{disposition}; filename="#{fallback}"; filename*=UTF-8''#{encoded})
  end
end
