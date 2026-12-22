defmodule Techat.Uploads.Storage do
  @moduledoc """
  Files on disk, in the `uploads/` folder of the data folder. Each file gets
  a random name of 32 hex digits, fanned into two levels of subfolders by its
  first four digits (`ab/cd/abcd…`) so no folder grows huge. A file is
  linked (or, across file systems, copied) to a temporary name beside its
  final one and renamed into place, so a half-written file never carries a
  real name.

  Files still being uploaded, before their message is sent, wait in the
  `tmp/` folder of the data folder (`pending_dir/0`), on the same file
  system, so storing one is a hard link rather than a copy. Nothing here knows about the
  database; `Techat.Uploads` keeps rows and files in step.
  """

  @name_format ~r/\A[0-9a-f]{2}\/[0-9a-f]{2}\/[0-9a-f]{32}\z/
  @tmp_suffix ".tmp"

  @doc "The uploads folder."
  def root, do: Path.join(Techat.Data.dir!(), "uploads")

  @doc "The folder for files still being uploaded."
  def pending_dir, do: Path.join(Techat.Data.dir!(), "tmp")

  @doc "Creates the pending folder, empty. Run at start: nothing in it outlives the app."
  def reset_pending! do
    dir = pending_dir()
    File.rm_rf!(dir)
    File.mkdir_p!(dir)
    :ok
  end

  @doc "The path of a stored file. Raises for anything that is not a stored name."
  def path!(stored_name) do
    if valid_name?(stored_name),
      do: Path.join(root(), stored_name),
      else: raise(ArgumentError, "not a stored name")
  end

  @doc "True for a name this module makes."
  def valid_name?(name), do: is_binary(name) and name =~ @name_format

  @doc """
  Puts the file at `source` into the uploads folder under a new random
  name and returns `{:ok, stored_name}`.
  """
  def put(source) do
    put_with(&link_or_copy(source, &1))
  end

  @doc """
  Writes `data` (binary or iodata) into the uploads folder under a new random
  name, atomically via a temporary file, and returns `{:ok, stored_name}`.
  """
  def put_binary(data) when is_binary(data) or is_list(data) do
    put_with(&File.write(&1, data))
  end

  defp put_with(writer) do
    hex = Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
    name = Path.join([binary_part(hex, 0, 2), binary_part(hex, 2, 2), hex])
    final = Path.join(root(), name)
    tmp = final <> "-" <> Base.encode16(:crypto.strong_rand_bytes(4), case: :lower) <> @tmp_suffix

    with :ok <- File.mkdir_p(Path.dirname(final)),
         :ok <- writer.(tmp),
         :ok <- File.rename(tmp, final) do
      {:ok, name}
    else
      {:error, reason} ->
        File.rm(tmp)
        {:error, reason}
    end
  end

  # A hard link shares the bytes with the pending file, which LiveView
  # removes later; it needs the same file system, so a copy is the fallback.
  defp link_or_copy(source, tmp) do
    case File.ln(source, tmp) do
      :ok ->
        :ok

      {:error, _} ->
        case File.copy(source, tmp) do
          {:ok, _bytes} -> :ok
          error -> error
        end
    end
  end

  @doc "Removes stored files. A file already gone is not an error."
  def delete(stored_names) do
    for name <- List.wrap(stored_names), valid_name?(name), do: File.rm(Path.join(root(), name))
    :ok
  end

  @doc """
  Every entry in the pending folder (a file, or a folder an API upload
  writes into) whose newest change is before `cutoff` (a Unix time in
  seconds). Whatever left it there, nothing still uploading is that old.
  """
  def list_pending_older_than(cutoff) do
    dir = pending_dir()

    case File.ls(dir) do
      {:ok, names} ->
        names
        |> Enum.map(&Path.join(dir, &1))
        |> Enum.filter(&(newest_mtime(&1) < cutoff))

      _ ->
        []
    end
  end

  defp newest_mtime(path) do
    case File.lstat(path, time: :posix) do
      {:ok, %{type: :directory, mtime: mtime}} ->
        path
        |> Path.join("*")
        |> Path.wildcard(match_dot: true)
        |> Enum.map(&mtime/1)
        |> Enum.max(fn -> mtime end)
        |> max(mtime)

      {:ok, %{mtime: mtime}} ->
        mtime

      _ ->
        0
    end
  end

  defp mtime(path) do
    case File.lstat(path, time: :posix) do
      {:ok, %{mtime: mtime}} -> mtime
      _ -> 0
    end
  end

  @doc """
  Every file in the uploads folder last changed before `cutoff` (a Unix
  time in seconds), as `{:stored, name}` or `{:other, path}`: a temporary
  file left by a copy that never finished, or anything else.
  """
  def list_older_than(cutoff) do
    root = root()

    Path.wildcard(Path.join(root, "*/*/*"), match_dot: true)
    |> Enum.flat_map(fn path ->
      case File.stat(path, time: :posix) do
        {:ok, %{type: :regular, mtime: mtime}} when mtime < cutoff ->
          name = Path.relative_to(path, root)
          [if(valid_name?(name), do: {:stored, name}, else: {:other, path})]

        _ ->
          []
      end
    end)
  end
end
