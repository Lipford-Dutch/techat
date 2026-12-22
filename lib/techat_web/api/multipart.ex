defmodule TechatWeb.Api.Multipart do
  @moduledoc """
  Reads the `multipart/form-data` body of `POST /api/rooms/:room/files`,
  which the endpoint leaves unread (`TechatWeb.Api.Parsers`) so nothing is
  read before the token is checked.

  Each `file` part streams into a folder of its own for this request,
  inside the data folder's pending folder
  (`Techat.Uploads.Storage.pending_dir/0`, where the page's uploads wait,
  so storing a file is a hard link). Reading stops as soon as a file
  passes the page's size limit or a message would carry more files than
  the page allows (`Techat.Uploads`); everything else about the files is
  decided where the page's are, when the message is posted. The text
  fields are `body`, `thread`, `work_label` and `also_send_to_room`, each
  at most once and at most 64 KB. Any other part is refused.

  ## Bytes, time and cleanup

  Bytes count against the member's hourly upload allowance
  (`Techat.Uploads.ByteLimiter`) as they arrive, before they are written,
  so a failing upload cannot fill the disk for free. The files carry what
  was counted as `:reserved`, so a posted message is charged once; the
  caller gives the bytes back with `finish/2` when no message was made.

  A small watcher process outlives the request: whatever ends it (a
  refusal, a body cut short, the client going away, the request process
  being killed), the request's folder is removed and bytes counted for an
  upload that made no message are given back. It also ends a read that is
  too slow: after a #{div(60_000, 1000)} s grace the body must keep an average of at
  least 64 KB/s (512 kbit/s, a slow mobile uplink). A full upload of the
  largest message at that rate still fits; a client sending a byte now and
  then is stopped within about a minute. A body that blocks mid-chunk
  cannot be interrupted from inside the request, so the watcher ends the
  request process itself. Anything a crash of the whole server leaves
  behind is removed by `Techat.Uploads.sweep/1`.
  """

  alias Techat.Uploads
  alias Techat.Uploads.{ByteLimiter, Storage}

  @fields ~w(body thread work_label also_send_to_room)
  @field_max 65_536
  @header_max 16_384
  @chunk 65_536
  @grace_ms 60_000
  @min_bytes_per_second 65_536

  @doc """
  The slowest average rate a body may arrive at after the grace period, in
  bytes a second (#{@min_bytes_per_second}), and the grace in milliseconds
  (#{@grace_ms}). Tests set them under this module as `:min_bytes_per_second`
  and `:grace_ms`.
  """
  def min_bytes_per_second, do: config(:min_bytes_per_second, @min_bytes_per_second)
  def grace_ms, do: config(:grace_ms, @grace_ms)

  defp config(key, default),
    do: :techat |> Application.get_env(__MODULE__, []) |> Keyword.get(key, default)

  @doc """
  Reads the body for `member_id`:
  `{:ok, %{files: [%{path:, name:, reserved:}], fields: %{}, guard: pid}, conn}`,
  or `{:error, reason, conn}` with everything already removed and given
  back. `reason` is `:not_multipart`, `:malformed`, `:headers_too_long`,
  `{:duplicate, name}`, `{:unknown_part, name}`, `{:field_too_long, name}`,
  `:too_many_files`, `:upload_too_large` or `:upload_bytes_exceeded`.
  Call `finish/2` once the message is posted or refused.
  """
  def read(conn, member_id) when is_integer(member_id) do
    if multipart?(conn) do
      dir =
        Path.join(
          Storage.pending_dir(),
          "api-" <> Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
        )

      File.mkdir_p!(dir)
      guard = start_guard(self(), dir, member_id)
      state = %{dir: dir, guard: guard, member_id: member_id}

      result =
        try do
          parts(conn, state, %{files: [], fields: %{}})
        rescue
          # A body cut short (Plug raises "invalid multipart") or a read
          # that timed out (Bandit raises a 4xx).
          error ->
            if Plug.Exception.status(error) in 400..499 or
                 match?(%RuntimeError{message: "invalid multipart" <> _}, error),
               do: {:error, :malformed, conn},
               else: reraise(error, __STACKTRACE__)
        end

      case result do
        {:ok, form, conn} ->
          send(guard, :read_done)
          {:ok, %{form | files: Enum.reverse(form.files)} |> Map.put(:guard, guard), conn}

        {:error, reason, conn} ->
          finish(%{guard: guard}, false)
          {:error, reason, conn}
      end
    else
      {:error, :not_multipart, conn}
    end
  end

  @doc """
  Ends the upload: removes its folder and, unless `posted?` (its bytes
  went into a message), gives back the bytes it counted. Waits for it, so
  the folder is gone when this returns.
  """
  def finish(%{guard: guard}, posted?) when is_pid(guard) do
    ref = Process.monitor(guard)
    send(guard, {:finish, posted?})

    receive do
      {:DOWN, ^ref, :process, _, _} -> :ok
    after
      5_000 -> :ok
    end
  end

  def finish(_form, _posted?), do: :ok

  defp multipart?(conn) do
    with [type | _] <- Plug.Conn.get_req_header(conn, "content-type"),
         {:ok, "multipart", "form-data", %{"boundary" => boundary}} <-
           Plug.Conn.Utils.content_type(type) do
      boundary != ""
    else
      _ -> false
    end
  end

  defp parts(conn, state, form) do
    case Plug.Conn.read_part_headers(conn, length: @header_max, read_length: @header_max) do
      {:ok, headers, conn} ->
        case part(conn, state, headers, form) do
          {:ok, form, conn} -> parts(conn, state, form)
          error -> error
        end

      {:error, :too_large, conn} ->
        {:error, :headers_too_long, conn}

      {:done, conn} ->
        {:ok, form, conn}
    end
  end

  defp part(conn, state, headers, form) do
    case disposition(headers) do
      {"file", filename} -> file_part(conn, state, filename, form)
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

  # RFC 5987 `filename*` first (charset UTF-8 in any case, any language
  # tag, as the page's own downloads send it), then `filename`.
  @doc false
  def filename(%{"filename*" => value} = params) do
    with [charset, _language, encoded] <- String.split(value, "'", parts: 3),
         "utf-8" <- String.downcase(charset),
         name = URI.decode(encoded),
         true <- String.valid?(name) do
      name
    else
      _ -> filename(Map.delete(params, "filename*"))
    end
  rescue
    ArgumentError -> filename(Map.delete(params, "filename*"))
  end

  def filename(%{"filename" => name}), do: name
  def filename(_params), do: nil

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

  defp file_part(conn, state, name, form) do
    if length(form.files) >= Uploads.max_files() do
      {:error, :too_many_files, conn}
    else
      path = Path.join(state.dir, Integer.to_string(length(form.files)))
      {:ok, io} = File.open(path, [:binary, :write, :exclusive])

      result =
        try do
          copy(conn, state, io, 0, Uploads.max_upload_bytes())
        after
          File.close(io)
        end

      case result do
        {:ok, size, conn} ->
          file = %{path: path, name: name, reserved: size}
          {:ok, %{form | files: [file | form.files]}, conn}

        error ->
          error
      end
    end
  end

  defp copy(conn, state, io, size, max) do
    case Plug.Conn.read_part_body(conn, length: @chunk, read_length: @chunk) do
      {:done, conn} ->
        {:error, :malformed, conn}

      {status, data, conn} ->
        size = size + byte_size(data)

        cond do
          size > max ->
            {:error, :upload_too_large, conn}

          ByteLimiter.reserve(state.member_id, byte_size(data)) != :ok ->
            {:error, :upload_bytes_exceeded, conn}

          true ->
            send(state.guard, {:counted, byte_size(data)})

            cond do
              :ok != IO.binwrite(io, data) -> {:error, :malformed, conn}
              status == :ok -> {:ok, size, conn}
              true -> copy(conn, state, io, size, max)
            end
        end
    end
  end

  ## The watcher

  defp start_guard(owner, dir, member_id) do
    spawn(fn ->
      ref = Process.monitor(owner)

      guard(%{
        owner: owner,
        ref: ref,
        dir: dir,
        member_id: member_id,
        counted: 0,
        started: System.monotonic_time(:millisecond),
        grace_ms: grace_ms(),
        rate: min_bytes_per_second(),
        reading?: true
      })
    end)
  end

  defp guard(state) do
    receive do
      {:counted, bytes} ->
        guard(%{state | counted: state.counted + bytes})

      :read_done ->
        guard(%{state | reading?: false})

      {:finish, posted?} ->
        done(state, posted?)

      {:DOWN, ref, :process, _, _} when ref == state.ref ->
        done(state, false)
    after
      min(1_000, state.grace_ms) ->
        if state.reading? and too_slow?(state), do: Process.exit(state.owner, :kill)
        guard(state)
    end
  end

  defp too_slow?(state) do
    elapsed = System.monotonic_time(:millisecond) - state.started
    elapsed > state.grace_ms + div(state.counted * 1000, state.rate)
  end

  defp done(state, posted?) do
    unless posted?, do: ByteLimiter.release(state.member_id, state.counted)
    File.rm_rf(state.dir)
  end
end
