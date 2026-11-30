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
  Lists the archive at `path` without unpacking it. Returns `{:ok, names}`
  when every entry is a plain file at an allowed path, each once, or
  `{:error, reason}` naming what is wrong.
  """
  def entries(path) do
    case :erl_tar.table(String.to_charlist(path), [:compressed, :verbose]) do
      {:ok, table} -> check(Enum.map(table, &entry/1))
      {:error, _} -> {:error, "it is not a techat backup (not a .tar.gz file)"}
    end
  end

  @doc "Unpacks the archive at `path` into `dir`. Call `entries/1` first."
  def unpack(path, dir) do
    case :erl_tar.extract(String.to_charlist(path), [:compressed, cwd: String.to_charlist(dir)]) do
      :ok -> :ok
      {:error, reason} -> {:error, "it could not be unpacked: #{inspect(reason)}"}
    end
  end

  defp entry({name, type, _size, _mtime, _mode, _uid, _gid}), do: {to_string(name), type}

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
