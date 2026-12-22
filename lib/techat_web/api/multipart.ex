defmodule TechatWeb.Api.Multipart do
  @moduledoc """
  Reads the `multipart/form-data` body of `POST /api/rooms/:room/files`,
  which the endpoint leaves unread (`TechatWeb.Api.Parsers`) so nothing is
  read before the token is checked.

  Each `file` part streams into a new file in the data folder's pending
  folder (`Techat.Uploads.Storage.pending_dir/0`, the folder the page's
  uploads wait in, so storing it is a hard link). Reading stops as soon as
  a file passes the page's size limit or a message would carry more files
  than the page allows (`Techat.Uploads`); everything else about the files
  is decided where the page's are, when the message is posted. The text
  fields are `body`, `thread`, `work_label` and `also_send_to_room`, each
  at most once and at most 64 KB. Any other part is refused.

  The caller removes the files with `cleanup/1` once the message is posted
  or refused; any left by a crash are swept with the pending folder.
  """

  alias Techat.Uploads
  alias Techat.Uploads.Storage

  @fields ~w(body thread work_label also_send_to_room)
  @field_max 65_536
  @header_max 16_384
  @chunk 1_000_000

  @doc """
  `{:ok, %{files: [%{path:, name:}], fields: %{}}, conn}`, or
  `{:error, reason, conn}` with the files read so far removed. `reason` is
  `:not_multipart`, `:malformed`, `:headers_too_long`, `{:duplicate, name}`,
  `{:unknown_part, name}`, `{:field_too_long, name}`, `:too_many_files` or
  `:upload_too_large`.
  """
  def read(conn) do
    if multipart?(conn) do
      File.mkdir_p(Storage.pending_dir())

      try do
        parts(conn, %{files: [], fields: %{}})
      rescue
        # A body cut short (Plug raises "invalid multipart") or a read that
        # timed out (Bandit raises a 4xx).
        error ->
          if Plug.Exception.status(error) in 400..499 or
               match?(%RuntimeError{message: "invalid multipart" <> _}, error),
             do: {:error, :malformed, conn},
             else: reraise(error, __STACKTRACE__)
      end
    else
      {:error, :not_multipart, conn}
    end
  end

  @doc "Removes the files `read/1` wrote."
  def cleanup(%{files: files}), do: Enum.each(files, &File.rm(&1.path))
  def cleanup(_form), do: :ok

  defp multipart?(conn) do
    with [type | _] <- Plug.Conn.get_req_header(conn, "content-type"),
         {:ok, "multipart", "form-data", %{"boundary" => boundary}} <-
           Plug.Conn.Utils.content_type(type) do
      boundary != ""
    else
      _ -> false
    end
  end

  defp parts(conn, form) do
    case Plug.Conn.read_part_headers(conn, length: @header_max, read_length: @header_max) do
      {:ok, headers, conn} ->
        case part(conn, headers, form) do
          {:ok, form, conn} -> parts(conn, form)
          {:error, reason, conn} -> fail(conn, form, reason)
        end

      {:error, :too_large, conn} ->
        fail(conn, form, :headers_too_long)

      {:done, conn} ->
        {:ok, %{form | files: Enum.reverse(form.files)}, conn}
    end
  end

  defp fail(conn, form, reason) do
    cleanup(form)
    {:error, reason, conn}
  end

  defp part(conn, headers, form) do
    case disposition(headers) do
      {"file", filename} -> file_part(conn, filename, form)
      {name, nil} when name in @fields -> field_part(conn, name, form)
      {name, _} when is_binary(name) -> {:error, {:unknown_part, name}, conn}
      :error -> {:error, :malformed, conn}
    end
  end

  # The part's name and file name (nil when none) from Content-Disposition.
  defp disposition(headers) do
    with {_, value} <- List.keyfind(headers, "content-disposition", 0),
         [_, params] <- :binary.split(value, ";"),
         %{"name" => name} = params <- Plug.Conn.Utils.params(params) do
      {name, filename(params)}
    else
      _ -> :error
    end
  end

  defp filename(%{"filename*" => "utf-8''" <> encoded}) do
    name = URI.decode(encoded)
    if String.valid?(name), do: name, else: nil
  rescue
    ArgumentError -> nil
  end

  defp filename(%{"filename" => name}), do: name
  defp filename(_params), do: nil

  defp field_part(conn, name, form) do
    if Map.has_key?(form.fields, name) do
      {:error, {:duplicate, name}, conn}
    else
      case Plug.Conn.read_part_body(conn, length: @field_max, read_length: @field_max) do
        {:ok, value, conn} -> {:ok, put_in(form.fields[name], value), conn}
        {:more, _, conn} -> {:error, {:field_too_long, name}, conn}
        {:done, conn} -> {:error, :malformed, conn}
      end
    end
  end

  defp file_part(conn, name, form) do
    if length(form.files) >= Uploads.max_files() do
      {:error, :too_many_files, conn}
    else
      path =
        Path.join(
          Storage.pending_dir(),
          "api-" <> Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
        )

      {:ok, io} = File.open(path, [:binary, :write, :exclusive])

      result =
        try do
          copy(conn, io, 0, Uploads.max_upload_bytes())
        after
          File.close(io)
        end

      case result do
        {:ok, conn} ->
          {:ok, %{form | files: [%{path: path, name: name} | form.files]}, conn}

        {:error, reason, conn} ->
          File.rm(path)
          {:error, reason, conn}
      end
    end
  end

  defp copy(conn, io, size, max) do
    result = Plug.Conn.read_part_body(conn, length: @chunk, read_length: @chunk)

    case result do
      {:done, conn} ->
        {:error, :malformed, conn}

      {status, data, conn} ->
        size = size + byte_size(data)

        cond do
          size > max ->
            {:error, :upload_too_large, conn}

          :ok != IO.binwrite(io, data) ->
            {:error, :malformed, conn}

          status == :ok ->
            {:ok, conn}

          true ->
            copy(conn, io, size, max)
        end
    end
  end
end
