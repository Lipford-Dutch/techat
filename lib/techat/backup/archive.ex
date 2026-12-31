defmodule Techat.Backup.Archive do
  @moduledoc """
  The `.tar.gz` file a backup is: which paths may be in one, writing it,
  and reading its table of contents safely before anything is unpacked.

  An archive holds `manifest.json`, `techat.db`, the files under `uploads/`
  by their stored names, and, when the install has them, `push_keys.json`
  and `secret_key_base`. Every entry is a plain file; nothing else is ever
  unpacked, so an archive cannot write outside the folder it is unpacked
  into or leave a link behind.
  """

  @singles ~w(manifest.json techat.db push_keys.json secret_key_base)
  @upload ~r/\Auploads\/[0-9a-f]{2}\/[0-9a-f]{2}\/[0-9a-f]{32}\z/

  @doc "True for a path that may be in a backup."
  def allowed?(name), do: name in @singles or name =~ @upload

  @doc "Writes `files` (`{archive_path, disk_path}`) to a new gzipped tar at `path`."
  def write(path, files) do
    with {:ok, tar} <- :erl_tar.open(String.to_charlist(path), [:write, :compressed]) do
      try do
        Enum.reduce_while(files, :ok, fn {name, source}, :ok ->
          case :erl_tar.add(tar, String.to_charlist(source), String.to_charlist(name), []) do
            :ok ->
              {:cont, :ok}

            {:error, reason} ->
              {:halt, {:error, "#{name} could not be added: #{inspect(reason)}"}}
          end
        end)
      after
        :erl_tar.close(tar)
      end
    else
      {:error, reason} -> {:error, "#{path} could not be written: #{inspect(reason)}"}
    end
  end

  @doc """
  Lists the archive at `path` without unpacking it. Returns `{:ok, names,
  bytes}`, `bytes` being the sizes its entries declare added up, when every
  entry is a plain file at an allowed path, each once, or `{:error, reason}`
  naming what is wrong.
  """
  def entries(path) do
    case :erl_tar.table(String.to_charlist(path), [:compressed, :verbose]) do
      {:ok, table} ->
        entries = Enum.map(table, &entry/1)

        with {:ok, names} <- check(Enum.map(entries, &Tuple.delete_at(&1, 2))),
             do: {:ok, names, entries |> Enum.map(&elem(&1, 2)) |> Enum.sum()}

      {:error, _} ->
        {:error,
         if(overwritten?(path),
           do:
             "the start of this backup was overwritten by the message techatctl printed, " <>
               "because both were sent to the same file (`2>&1`). It cannot be repaired. " <>
               "Use another backup",
           else: "it is not a techat backup (not a .tar.gz file)"
         )}
    end
  end

  # What `backup - >file 2>&1` left on Linux up to 1.5.3: the message, then the
  # rest of the archive. Not the message alone, which is a log, nor with a whole
  # archive after it, whose first two bytes are always these.
  defp overwritten?(path) do
    with {:ok, start} when is_binary(start) <-
           File.open(path, [:read, :binary], &IO.binread(&1, 4096)),
         [text] <- Regex.run(~r/\A(?:[\t -~]+\n)+/, start),
         rest = binary_part(start, byte_size(text), byte_size(start) - byte_size(text)) do
      text =~ ~r/^Backed up /m and rest =~ ~r/[\x00-\x08\x0E-\x1F]/ and
        not String.starts_with?(rest, <<0x1F, 0x8B>>)
    else
      _ -> false
    end
  end

  # How often a running unpack is measured against what the archive declared.
  @watch_ms 200

  @doc """
  Unpacks the archive at `path` into `dir`, the empty folder it gets alone.
  Call `entries/1` first. Stops, with `{:error, reason}`, as soon as the
  bytes written into `dir` pass `max_bytes` (what the entries declared), so
  an archive that says one size and holds another cannot fill the disk.
  """
  def unpack(path, dir, max_bytes) do
    task =
      Task.async(fn ->
        :erl_tar.extract(String.to_charlist(path), [:compressed, cwd: String.to_charlist(dir)])
      end)

    watch(task, dir, max_bytes)
  end

  defp watch(task, dir, max_bytes) do
    result = Task.yield(task, @watch_ms)

    cond do
      written(dir) > max_bytes ->
        if result == nil, do: Task.shutdown(task, :brutal_kill)
        {:error, "it holds more than its entries declare, so unpacking was stopped"}

      result == nil ->
        watch(task, dir, max_bytes)

      result == {:ok, :ok} ->
        :ok

      true ->
        reason = with {:ok, {:error, reason}} <- result, do: reason
        {:error, "it could not be unpacked: #{inspect(reason)}"}
    end
  end

  # The bytes of every plain file under `dir`.
  defp written(dir) do
    dir
    |> Techat.Data.find("**")
    |> Enum.reduce(0, fn file, sum ->
      case File.lstat(file) do
        {:ok, %{type: :regular, size: size}} -> sum + size
        _ -> sum
      end
    end)
  end

  defp entry({name, type, size, _mtime, _mode, _uid, _gid}), do: {to_string(name), type, size}

  defp check(entries) do
    names = Enum.map(entries, &elem(&1, 0))

    cond do
      Enum.any?(entries, fn {_name, type} -> type in [:symlink, :link] end) ->
        {:error, "it holds a link, which a techat backup never does"}

      Enum.any?(names, &outside?/1) ->
        {:error, "it holds a path outside the data folder"}

      Enum.any?(entries, fn {name, type} -> type != :regular or not allowed?(name) end) ->
        {:error, "it holds a file a techat backup never does"}

      length(Enum.uniq(names)) != length(names) ->
        {:error, "it holds the same file twice"}

      "manifest.json" not in names or "techat.db" not in names ->
        {:error, "it has no manifest or no database"}

      true ->
        {:ok, names}
    end
  end

  defp outside?(name) do
    String.starts_with?(name, "/") or ".." in Path.split(name)
  end
end
