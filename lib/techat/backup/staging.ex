defmodule Techat.Backup.Staging do
  @moduledoc """
  The private working folder of one backup or restore: `.backup-<hex>` or
  `.restore-<hex>` in the data folder, made readable by its owner only from
  the moment it exists (`mkdir -m 700`), so a copy of the database inside
  it is never readable by anyone else.

  Each holds a `Techat.FileLock` on its `.lock` file while it is in use.
  One whose lock nobody holds was left by a run that was killed or crashed,
  and `sweep/1` removes it: only folders with these exact names, never
  anything else, and never one holding data a restore replaced.
  """

  @name ~r/\A\.(backup|restore)-[0-9a-f]{16}\z/

  defstruct [:path, :lock]

  @doc "Makes a new staging folder of `kind` (`:backup` or `:restore`) in `dir`."
  def open(dir, kind) when kind in [:backup, :restore] do
    hex = Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
    path = Path.join(dir, ".#{kind}-#{hex}")

    case System.cmd("mkdir", ["-m", "700", path], stderr_to_stdout: true) do
      {_, 0} ->
        # Nobody else makes a folder of this name, so it is not `:busy`.
        case Techat.FileLock.take(Path.join(path, ".lock")) do
          {:ok, lock} ->
            {:ok, %__MODULE__{path: path, lock: lock}}

          :unseen ->
            File.rm_rf(path)

            {:error,
             "a program that is paused or hung is holding the working folder #{path}. " <>
               "Nothing was changed; end that program, then try again"}

          {:error, sentence} ->
            File.rm_rf(path)
            {:error, "#{sentence}. Nothing was changed; put that right, then try again"}
        end

      {output, _} ->
        {:error,
         if(Techat.Disk.full?(dir),
           do:
             "the disk that holds #{dir} is full. Nothing was changed; put that right, then try again",
           else: "a private working folder could not be made in #{dir}: #{String.trim(output)}"
         )}
    end
  end

  @doc "Removes the staging folder and everything in it."
  def close(%__MODULE__{path: path, lock: lock}) do
    Techat.FileLock.release(lock)
    File.rm_rf(path)
    :ok
  end

  @doc """
  A new file in the staging folder, empty and readable by its owner only,
  before anything is written into it.
  """
  def private_file(%__MODULE__{path: path}, name) do
    file = Path.join(path, name)
    File.write!(file, "", [:exclusive])
    File.chmod!(file, 0o600)
    file
  end

  @doc """
  Removes the staging folders in `dir` that no running backup or restore
  holds. Returns the names it removed.
  """
  def sweep(dir) do
    for path <- stale(dir), not unfinished_1_0?(path) do
      File.rm_rf!(path)
      Path.basename(path)
    end
  end

  @doc "The staging folders in `dir` that no running backup or restore holds."
  def stale(dir) do
    case File.ls(dir) do
      {:ok, names} ->
        for name <- Enum.sort(names),
            name =~ @name,
            path = Path.join(dir, name),
            stale?(path),
            do: path

      {:error, _} ->
        []
    end
  end

  @doc """
  True for a folder left by version 1.0.0 killed while its restore moved
  files. It kept what it replaced in `old/`, made just before the first
  move; with nothing there to replace, the database was the first to leave
  `new/` and other names are still in it. `Techat.Backup.Swap` undoes it.
  """
  def unfinished_1_0?(path) do
    case File.ls(Path.join(path, "old")) do
      {:ok, []} ->
        left = names_in(Path.join(path, "new"))
        "techat.db" not in left and left -- ["manifest.json"] != []

      {:ok, _replaced} ->
        true

      {:error, _} ->
        false
    end
  end

  defp names_in(dir) do
    case File.ls(dir) do
      {:ok, names} -> names
      {:error, _} -> []
    end
  end

  # Nobody holds its lock, and it is not one being made this moment (its
  # lock file not there yet).
  defp stale?(path) do
    lock = Path.join(path, ".lock")

    File.dir?(path) and not Techat.FileLock.held?(lock) and
      (File.exists?(lock) or older_than_a_minute?(path))
  end

  defp older_than_a_minute?(path) do
    case File.stat(path, time: :posix) do
      {:ok, %{mtime: mtime}} -> System.os_time(:second) - mtime > 60
      _ -> false
    end
  end

  @doc "One line about what `sweep/1` removed, or nil."
  def swept_message([]), do: nil

  def swept_message(names) do
    "Removed #{length(names)} working #{if length(names) == 1, do: "folder", else: "folders"} " <>
      "left by an interrupted backup or restore (#{Enum.join(names, ", ")})."
  end
end
