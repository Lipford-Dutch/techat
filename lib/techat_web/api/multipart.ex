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

  The request and a small watcher process share the count of bytes read
  and a flag saying the cleanup was done, so it is done exactly once, by
  whichever of them gets there first: the request in `finish/2` or on a
  failed read (also when the watcher is no longer alive), the watcher
  when the request process goes away (the client leaving, the request
  being killed). Either way the request's folder is removed and bytes
  counted for an upload that made no message are given back. A read that
  finds the watcher gone stops, since nothing would then end it if it
  were too slow.

  The watcher also ends a read that is too slow: after a
  #{div(60_000, 1000)} s grace the body must keep an average of at least
  64 KB/s (512 kbit/s, a slow mobile uplink), checked once a second on a
  timer of its own that arriving bytes cannot put off. A full upload of
  the largest message at that rate still fits; a client sending a byte
  now and then is stopped within about a minute. A body that blocks
  mid-chunk cannot be interrupted from inside the request, so the watcher
  ends the request process itself. Anything a crash of the whole server
  leaves behind is removed by `Techat.Uploads.sweep/1`.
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
  `{:ok, %{files: [%{path:, name:, reserved:}], fields: %{}, upload: upload}, conn}`,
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
      # Slot 1: bytes counted; slot 2: 1 once the cleanup was done.
      shared = :atomics.new(2, signed: false)
      upload = %{dir: dir, member_id: member_id, shared: shared, guard: nil}
      upload = %{upload | guard: start_guard(self(), upload)}

      result =
        try do
          parts(conn, upload, %{files: [], fields: %{}})
        rescue
          # A body cut short (Plug raises "invalid multipart") or a read
          # that timed out (Bandit raises a 4xx).
          error ->
            if Plug.Exception.status(error) in 400..499 or
                 match?(%RuntimeError{message: "invalid multipart" <> _}, error) do
              {:error, :malformed, conn}
            else
              finish(%{upload: upload}, false)
              reraise(error, __STACKTRACE__)
            end
        end

      case result do
        {:ok, form, conn} ->
          send(upload.guard, :read_done)
          {:ok, %{form | files: Enum.reverse(form.files)} |> Map.put(:upload, upload), conn}

        {:error, reason, conn} ->
          finish(%{upload: upload}, false)
          {:error, reason, conn}
      end
    else
      {:error, :not_multipart, conn}
    end
  end

  @doc """
  Ends the upload: stops its watcher, removes its folder and, unless
  `posted?` (its bytes went into a message), gives back the bytes it
  counted. Done here, in the calling process, so the folder is gone when
  this returns, whether or not the watcher is still alive.
  """
  def finish(%{upload: upload}, posted?) do
    Process.exit(upload.guard, :kill)
    clean_up(upload, posted?)
  end

  def finish(_form, _posted?), do: :ok

  # Done once, by the request or the watcher, whichever claims it first.
  defp clean_up(upload, posted?) do
    if :atomics.compare_exchange(upload.shared, 2, 0, 1) == :ok do
      unless posted?, do: ByteLimiter.release(upload.member_id, :atomics.get(upload.shared, 1))
      File.rm_rf(upload.dir)
    end

    :ok
  end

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
         false <- Regex.match?(~r/%(?![0-9A-Fa-f]{2})/, encoded),
         name = URI.decode(encoded),
         true <- String.valid?(name) do
      name
    else
      _ -> filename(Map.delete(params, "filename*"))
    end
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
    # The watcher is what ends a read that is too slow; without it the read
    # does not go on.
    unless Process.alive?(state.guard), do: raise("the upload's watcher stopped")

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
            :atomics.add(state.shared, 1, byte_size(data))

            cond do
              :ok != IO.binwrite(io, data) -> {:error, :malformed, conn}
              status == :ok -> {:ok, size, conn}
              true -> copy(conn, state, io, size, max)
            end
        end
    end
  end

  ## The watcher

  defp start_guard(owner, upload) do
    spawn(fn ->
      ref = Process.monitor(owner)
      grace_ms = grace_ms()
      tick = min(1_000, grace_ms)
      Process.send_after(self(), :tick, tick)

      guard(%{
        upload: upload,
        owner: owner,
        ref: ref,
        started: System.monotonic_time(:millisecond),
        grace_ms: grace_ms,
        tick: tick,
        rate: min_bytes_per_second(),
        reading?: true
      })
    end)
  end

  # The rate is checked on a timer of its own, so nothing the request does
  # can put the check off.
  defp guard(state) do
    receive do
      :tick ->
        if state.reading? and too_slow?(state), do: Process.exit(state.owner, :kill)
        Process.send_after(self(), :tick, state.tick)
        guard(state)

      :read_done ->
        guard(%{state | reading?: false})

      {:DOWN, ref, :process, _, _} when ref == state.ref ->
        clean_up(state.upload, false)
    end
  end

  defp too_slow?(state) do
    elapsed = System.monotonic_time(:millisecond) - state.started
    counted = :atomics.get(state.upload.shared, 1)
    elapsed > state.grace_ms + div(counted * 1000, state.rate)
  end
end
