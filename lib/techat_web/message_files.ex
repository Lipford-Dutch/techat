defmodule TechatWeb.MessageFiles do
  @moduledoc """
  The files chosen for a message in a LiveView, shared by the room's
  composer (`:files`) and the thread panel's (`:reply_files`), so both get
  the same limits and refusals.

  Each file uploads as soon as it is chosen, through
  `Techat.Uploads.PendingWriter` into the data folder's `tmp/`. Its declared
  size counts against the member's bytes per hour when it starts
  (`Techat.Uploads.ByteLimiter`). On send the files stay with LiveView
  (postponed) until the message is saved, so a refused send keeps them.

  ## What counted bytes become

  Bytes counted for a file that made no message are given back, by every
  door: a refused send gives back what its files held (sent again, they
  are counted again in full when the message is posted), and so does
  removing a file from the composer, and the page ending (closed,
  navigated away, crashed) with files still chosen. Bytes that went into
  a message stay counted, once. A small keeper process per LiveView holds
  what is counted for each chosen file and gives back whatever is still
  held when the LiveView ends; the validator that counts a file runs in
  the LiveView process but has no socket, so the keeper's pid is kept in
  that process's dictionary.
  """

  import Phoenix.LiveView, only: [allow_upload: 3, cancel_upload: 3, consume_uploaded_entries: 3]
  import Phoenix.Component, only: [upload_errors: 1, upload_errors: 2]

  alias Techat.Uploads
  alias Techat.Uploads.{ByteLimiter, PendingWriter}

  @doc "Declares the upload `name` on the socket with the message limits."
  def allow(socket, name) do
    member_id = socket.assigns.current_scope.member.id

    allow_upload(socket, name,
      accept: :any,
      max_entries: Uploads.max_files(),
      max_file_size: Uploads.max_upload_bytes(),
      auto_upload: true,
      validator: &reserve_held(member_id, &1),
      writer: fn _name, entry, _socket -> {PendingWriter, max_bytes: entry.client_size} end
    )
  end

  @doc false
  # Counts a file's declared size when its upload starts; the writer refuses
  # anything larger, so that is the most it can be. An HEIC photo is refused
  # here, by what the browser says it is, before any of it is sent (and by
  # its bytes again when it is posted, `Techat.Uploads.describe_all/1`).
  def reserve(member_id, %{client_size: size} = entry) when is_integer(size) do
    if Uploads.heic_name_or_type?(Map.get(entry, :client_name), Map.get(entry, :client_type)) do
      {:error, :heic}
    else
      case ByteLimiter.reserve(member_id, size) do
        :ok -> :ok
        {:error, reason} -> {:error, reason}
      end
    end
  end

  def reserve(_member_id, _entry), do: {:error, :upload_unreadable}

  @doc false
  # `reserve/2` for a message's file, held by the keeper until the file goes
  # into a message or is given back.
  def reserve_held(member_id, entry) do
    with :ok <- reserve(member_id, entry) do
      hold(member_id, key(entry), entry.client_size)
      :ok
    end
  end

  defp key(entry), do: {entry.upload_ref, entry.ref}

  @doc """
  Sends the chosen files: when every one has arrived and none was refused,
  calls `fun` with them (`%{path:, name:, reserved:}`). When `fun` returns
  `{:ok, _}` LiveView lets the files go; otherwise they stay chosen. Answers
  what `fun` answered, or `{:error, reason}` when the files are not ready.
  """
  def send(socket, name, fun) do
    with :ok <- ready(socket.assigns.uploads[name]) do
      keys = Enum.map(socket.assigns.uploads[name].entries, &key/1)

      files =
        consume_uploaded_entries(socket, name, fn %{path: path}, entry ->
          {:postpone, %{path: path, name: entry.client_name, reserved: held(key(entry))}}
        end)

      case fun.(files) do
        {:ok, _} = ok ->
          consume_uploaded_entries(socket, name, fn _meta, _entry -> {:ok, nil} end)
          keeper_call({:charged, keys})
          ok

        other ->
          keeper_call({:release, keys})
          other
      end
    end
  end

  # Every chosen file has arrived and none was refused.
  defp ready(upload) do
    errors = upload_errors(upload) ++ Enum.flat_map(upload.entries, &upload_errors(upload, &1))

    cond do
      errors != [] -> {:error, hd(errors)}
      Enum.any?(upload.entries, &(not &1.done?)) -> {:error, :files_pending}
      true -> :ok
    end
  end

  @doc "Removes one chosen file; a ref that is not there changes nothing."
  def cancel(socket, name, ref) when is_binary(ref) do
    case Enum.find(socket.assigns.uploads[name].entries, &(&1.ref == ref)) do
      nil ->
        socket

      entry ->
        keeper_call({:release, [key(entry)]})
        cancel_upload(socket, name, ref)
    end
  end

  def cancel(socket, _name, _ref), do: socket

  @doc "True for a refusal that is about files."
  def refusal?(reason),
    do:
      reason in [
        :too_large,
        :upload_too_large,
        :too_many_files,
        :uploads_too_fast,
        :upload_bytes_exceeded,
        :upload_unreadable,
        :heic,
        :files_pending,
        :external_client_failure
      ]

  ## The keeper

  @keeper {__MODULE__, :keeper}

  # Starts the calling LiveView's keeper the first time, and holds `bytes`
  # for the file `key`.
  defp hold(member_id, key, bytes) do
    keeper =
      case Process.get(@keeper) do
        pid when is_pid(pid) ->
          if Process.alive?(pid), do: pid, else: start_keeper(member_id)

        _ ->
          start_keeper(member_id)
      end

    send(keeper, {:hold, key, bytes})
  end

  defp start_keeper(member_id) do
    owner = self()
    pid = spawn(fn -> keeper(owner, Process.monitor(owner), member_id, %{}) end)
    Process.put(@keeper, pid)
    pid
  end

  # What the keeper holds for `key` now: the bytes counted when the file was
  # chosen, or 0 once they were given back.
  defp held(key), do: keeper_call({:held, key}) || 0

  defp keeper_call(message) do
    case Process.get(@keeper) do
      pid when is_pid(pid) ->
        ref = Process.monitor(pid)
        send(pid, {message, self(), ref})

        receive do
          {^ref, reply} ->
            Process.demonitor(ref, [:flush])
            reply

          {:DOWN, ^ref, :process, _, _} ->
            nil
        after
          5_000 ->
            Process.demonitor(ref, [:flush])
            nil
        end

      _ ->
        nil
    end
  end

  defp keeper(owner, ref, member_id, held) do
    receive do
      {:hold, key, bytes} ->
        keeper(owner, ref, member_id, Map.put(held, key, bytes))

      {{:held, key}, from, tag} ->
        send(from, {tag, Map.get(held, key)})
        keeper(owner, ref, member_id, held)

      {{:charged, keys}, from, tag} ->
        send(from, {tag, :ok})
        keeper(owner, ref, member_id, Map.drop(held, keys))

      {{:release, keys}, from, tag} ->
        {given, held} = Map.split(held, keys)
        ByteLimiter.release(member_id, given |> Map.values() |> Enum.sum())
        send(from, {tag, :ok})
        keeper(owner, ref, member_id, held)

      {:DOWN, ^ref, :process, _, _} ->
        ByteLimiter.release(member_id, held |> Map.values() |> Enum.sum())
    end
  end
end
