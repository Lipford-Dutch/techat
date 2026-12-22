defmodule TechatWeb.Api.FileController do
  @moduledoc """
  Files for agents and personal access tokens: a file's metadata with a
  fresh signed address (`GET /api/files/:id`), the address itself
  (`GET /api/files/:id/download?token=...`, no `Authorization` header;
  see `TechatWeb.Api.FileAddress`) and attaching files to a new message
  (`POST /api/rooms/:room/files`, `multipart/form-data`).

  Attaching goes through `Techat.Chat.create_message/4`, the path the
  page's composer takes, so every rule about files is the page's: the type
  decided from the bytes, the size limit, metadata removed, HEIC refused,
  the uploads per member and the files per message. Its refusals are the
  page's sentences (`TechatWeb.UploadComponents.refusal/1`) with the API's
  codes: 413 too large, 415 HEIC, 429 over a limit and 422 for the rest.
  """
  use TechatWeb, :controller

  alias Techat.{Chat, Idempotency, Uploads}

  alias TechatWeb.Api.{
    Errors,
    FallbackController,
    FileAddress,
    JSON,
    MessageController,
    Multipart,
    Params
  }

  action_fallback TechatWeb.Api.FallbackController

  @doc "`GET /api/files/:id`: the file's metadata, its message and room, and a fresh `url`."
  def show(conn, %{"id" => id}) do
    scope = conn.assigns.current_scope

    with :ok <- FileAddress.limit(scope.member.id),
         {:ok, upload} <- Uploads.get_attachment(scope, id) do
      json(conn, file(upload, scope))
    else
      {:error, :too_fast} -> too_fast(conn)
      error -> error
    end
  end

  @doc false
  # The shape `GET /api/files/:id` and MCP `get_file` answer.
  def file(upload, scope) do
    upload
    |> JSON.file(scope)
    |> Map.merge(%{message_id: upload.message_id, room: upload.message.room.slug})
  end

  @doc """
  `GET` (and `HEAD`) `/api/files/:id/download?token=...`: the file, as a
  download, while the address holds. Served as the page serves a download:
  `Content-Disposition: attachment`, the stored type, `nosniff`, a
  sandboxing policy and no shared cache. Anything else is the API's 404.
  """
  def download(conn, %{"id" => id} = params) do
    with {:ok, upload} <- FileAddress.fetch(id, params["token"]),
         path = Uploads.path(upload),
         true <- File.regular?(path) || {:error, :not_found} do
      conn
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header("content-security-policy", "sandbox; default-src 'none'")
      |> put_resp_header(
        "content-disposition",
        TechatWeb.UploadController.content_disposition("attachment", upload.original_name)
      )
      |> put_resp_content_type(upload.content_type, nil)
      |> send_file(200, path)
    else
      {:error, :too_fast} -> too_fast(conn)
      _ -> Errors.not_found(conn)
    end
  end

  @doc """
  `GET` (and `HEAD`) `/api/files/:id/thumbnail?token=...`: an image's
  thumbnail, always `image/webp`, while the address holds
  (`TechatWeb.Api.FileAddress.thumbnail_url/3`). A file with no thumbnail
  is the API's 404.
  """
  def thumbnail(conn, %{"id" => id} = params) do
    with {:ok, upload} <- FileAddress.fetch(id, params["token"], :thumbnail),
         path when is_binary(path) <- Uploads.thumbnail_path(upload) || {:error, :not_found},
         true <- File.regular?(path) || {:error, :not_found} do
      conn
      |> TechatWeb.UploadController.put_thumbnail_headers()
      |> put_resp_header("cache-control", "private, no-store")
      |> send_file(200, path)
    else
      {:error, :too_fast} -> too_fast(conn)
      _ -> Errors.not_found(conn)
    end
  end

  @doc """
  `POST /api/rooms/:room/files`: one or more `file` parts, with optional
  `body`, `thread`, `work_label` and `also_send_to_room`, as one new
  message. Honours `Idempotency-Key` as posting a message does.
  """
  def create(conn, %{"room" => slug}) do
    scope = conn.assigns.current_scope

    # Who may post is checked before any of the body is read, and again
    # when the message is saved.
    with {:ok, room} <- Chat.get_room(scope, slug),
         :ok <- Chat.check_post(scope, room) do
      case Multipart.read(conn, scope.member.id) do
        {:ok, form, conn} ->
          # Posted means a new message took the bytes: they stay counted.
          # A refusal, or a replay of an earlier request, gives them back.
          {conn, posted?} =
            try do
              post(conn, scope, room, form)
            rescue
              error ->
                Multipart.finish(form, false)
                reraise error, __STACKTRACE__
            end

          Multipart.finish(form, posted?)
          conn

        {:error, reason, conn} ->
          refuse(conn, reason)
      end
    end
  end

  defp post(conn, scope, room, %{files: files, fields: fields}) do
    result =
      with true <- files != [] || {:error, :no_file},
           {:ok, thread} <- MessageController.param(Params.id(fields, "thread")),
           {:ok, also?} <- also(fields["also_send_to_room"]) do
        attrs = %{
          "body" => fields["body"] || "",
          "parent_id" => thread,
          "also_in_room" => also?,
          "work_label" => fields["work_label"]
        }

        Idempotency.run(scope, idempotency_key(conn), "files", fn ->
          Chat.create_message(scope, room, attrs, files)
        end)
      end

    posted? = match?({:ok, _}, result)

    case replayed(result, scope) do
      {:ok, message} ->
        {:ok, message} = Chat.get_message(scope, message.id)

        conn =
          conn
          |> put_status(:created)
          |> json(JSON.message(message, room.slug, scope))

        {conn, posted?}

      error ->
        {refuse(conn, error), false}
    end
  end

  defp also(nil), do: {:ok, false}
  defp also(value) when value in ["true", "1", "on"], do: {:ok, true}
  defp also(value) when value in ["false", "0", ""], do: {:ok, false}
  defp also(_), do: {:error, {:bad_param, "also_send_to_room"}}

  defp replayed({:replay, id}, scope), do: Chat.get_message(scope, id)
  defp replayed(result, _scope), do: result

  defp idempotency_key(conn), do: MessageController.idempotency_key(conn)

  defp refuse(conn, {:error, reason}), do: refuse(conn, reason)

  defp refuse(conn, :not_multipart) do
    conn
    |> Errors.send_error(
      415,
      "unsupported_media_type",
      "Send the files as multipart/form-data, each in a part named file."
    )
  end

  defp refuse(conn, :malformed),
    do:
      Errors.bad_request(
        conn,
        "The multipart body is malformed. Check it against docs/AGENTS-API.md."
      )

  defp refuse(conn, :headers_too_long),
    do: Errors.bad_request(conn, "A part's headers are over 16 KB. Use a shorter file name.")

  defp refuse(conn, {:duplicate, name}),
    do: Errors.bad_request(conn, "#{name} was sent more than once. Send it once.")

  defp refuse(conn, {:unknown_part, name}),
    do:
      Errors.bad_request(
        conn,
        "Unknown part #{inspect(String.slice(name, 0, 40))}. Send file parts and body, thread, work_label or also_send_to_room."
      )

  defp refuse(conn, {:field_too_long, name}),
    do: Errors.bad_request(conn, "#{name} is over 64 KB.")

  defp refuse(conn, :no_file),
    do:
      Errors.send_error(
        conn,
        422,
        "no_file",
        "Attach at least one file, in a part named file. To post text alone, use POST /api/rooms/:room/messages."
      )

  defp refuse(conn, reason) when reason in [:upload_too_large, :too_large],
    do: Errors.send_error(conn, 413, "upload_too_large", upload_refusal(:upload_too_large))

  defp refuse(conn, :heic),
    do: Errors.send_error(conn, 415, "heic", upload_refusal(:heic))

  defp refuse(conn, reason) when reason in [:uploads_too_fast, :upload_bytes_exceeded] do
    conn
    |> put_resp_header("retry-after", "60")
    |> Errors.send_error(429, Atom.to_string(reason), upload_refusal(reason))
  end

  defp refuse(conn, reason) when reason in [:too_many_files, :upload_unreadable],
    do: Errors.send_error(conn, 422, Atom.to_string(reason), upload_refusal(reason))

  defp refuse(conn, reason), do: FallbackController.call(conn, {:error, reason})

  defp upload_refusal(reason), do: TechatWeb.UploadComponents.refusal(reason)

  defp too_fast(conn) do
    conn
    |> put_resp_header("retry-after", "10")
    |> Errors.send_error(429, "rate_limited", "Fetching files too fast. Wait a few seconds.")
  end
end
