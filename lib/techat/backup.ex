defmodule Techat.Backup do
  @moduledoc """
  Backup and restore of a data folder, for `mix techat.backup`,
  `mix techat.restore` and `techatctl` (`Techat.Release`).

  A backup is one `.tar.gz` (`Techat.Backup.Archive`) holding a consistent
  copy of the database made while the app runs, the uploaded files, the
  push keys and the generated secret, with a manifest of counts and
  checksums (`Techat.Backup.Manifest`). The upload temp folder is never in
  one. A restore checks all of that before it changes anything, refuses
  while a server is using the folder, and keeps what it replaces.
  """

  alias Techat.Backup.{Archive, Database, Manifest}

  @db "techat.db"
  # Kept as they are when an archive does not hold them.
  @optional ~w(push_keys.json secret_key_base)

  @doc """
  Writes a backup of the data folder `dir` to `archive`, a new file.
  Returns `{:ok, manifest}` or `{:error, reason}`.
  """
  def create(dir, archive) do
    archive = Path.expand(archive)
    db = Path.join(dir, @db)

    cond do
      File.exists?(archive) ->
        {:error, "#{archive} already exists; give a new file name"}

      not File.regular?(db) ->
        {:error, "there is no database in #{dir} to back up"}

      true ->
        work = Path.join(Path.dirname(archive), ".techat-backup-#{random()}")
        File.mkdir_p!(work)

        try do
          write_backup(dir, db, work, archive)
        after
          File.rm_rf(work)
        end
    end
  end

  defp write_backup(dir, db, work, archive) do
    copy = Path.join(work, @db)
    partial = archive <> ".partial"

    with :ok <- Database.snapshot(db, copy) do
      files =
        [{@db, copy}] ++
          upload_files(dir) ++
          for name <- @optional,
              File.regular?(Path.join(dir, name)),
              do: {name, Path.join(dir, name)}

      manifest = Manifest.build(files, Database.counts(copy), Database.schema_version(copy))
      manifest_path = Path.join(work, "manifest.json")
      File.write!(manifest_path, Jason.encode_to_iodata!(manifest, pretty: true))

      # It holds the install's secrets, so only its owner may read it.
      File.touch!(partial)
      File.chmod!(partial, 0o600)

      case Archive.write(partial, [{"manifest.json", manifest_path} | files]) do
        :ok ->
          File.rename!(partial, archive)
          {:ok, manifest}

        error ->
          File.rm(partial)
          error
      end
    end
  end

  # Stored files only: never a half-copied temporary or anything else.
  defp upload_files(dir) do
    root = Path.join(dir, "uploads")

    Path.wildcard(Path.join(root, "*/*/*"), match_dot: true)
    |> Enum.map(&{Path.join("uploads", Path.relative_to(&1, root)), &1})
    |> Enum.filter(fn {name, path} -> Archive.allowed?(name) and File.regular?(path) end)
    |> Enum.sort()
  end

  @doc """
  Restores the backup `archive` into the data folder `dir`.

  Refuses, changing nothing, when a server is using the folder, when the
  archive is not a whole techat backup (a path outside the folder, a link,
  a file that fails its checksum, a database that fails SQLite's integrity
  check, or one from a newer techat), and when the folder already holds data
  unless `force: true`. What it replaces is moved, not deleted, into
  `before-restore-<time>/` in the folder. The restored database is migrated
  to this version and its search index rebuilt if empty.

  Returns `{:ok, summary}` or `{:error, reason}`.
  """
  def restore(archive, dir, opts \\ []) do
    archive = Path.expand(archive)
    File.mkdir_p!(dir)

    with :ok <- not_serving(dir),
         :ok <- readable(archive),
         {:ok, names} <- Archive.entries(archive),
         :ok <- empty_or_forced(dir, opts[:force]) do
      work = Path.join(dir, ".restore-#{random()}")
      File.mkdir_p!(work)

      try do
        with :ok <- Archive.unpack(archive, work),
             {:ok, manifest} <- verify(work, names),
             :ok <- not_serving(dir) do
          kept = swap(dir, work, names)
          {:ok, ran, indexed} = Database.migrate(Path.join(dir, @db))

          {:ok, %{manifest: manifest, kept: kept, migrations_run: ran, messages_indexed: indexed}}
        end
      after
        File.rm_rf(work)
      end
    end
  end

  defp not_serving(dir) do
    if Techat.ServingLock.held?(dir),
      do: {:error, "techat is running on #{dir}; stop it first, then restore"},
      else: :ok
  end

  defp readable(archive) do
    if File.regular?(archive), do: :ok, else: {:error, "#{archive} is not a file"}
  end

  defp empty_or_forced(_dir, true), do: :ok

  defp empty_or_forced(dir, _) do
    db = Path.join(dir, @db)
    has_db = File.regular?(db) and File.stat!(db).size > 0

    if has_db or upload_files(dir) != [],
      do: {:error, "#{dir} already holds data; pass --force to replace it (a copy is kept)"},
      else: :ok
  end

  defp verify(work, names) do
    unpacked = List.delete(names, "manifest.json")
    db = Path.join(work, @db)

    # A link could only appear if the table and the unpacked files disagree.
    with true <-
           Enum.all?(names, &plain_file?(Path.join(work, &1))) ||
             {:error, "it holds something other than plain files"},
         {:ok, manifest} <-
           Manifest.verify(File.read!(Path.join(work, "manifest.json")), work, unpacked),
         true <- Database.intact?(db) || {:error, "its database fails SQLite's integrity check"},
         true <-
           Database.schema_version(db) <= Database.latest_migration() ||
             {:error, "it was made by a newer version of techat; update techat first"} do
      {:ok, manifest}
    end
  end

  defp plain_file?(path), do: match?({:ok, %{type: :regular}}, File.lstat(path))

  # Moves what the archive replaces into a safety folder, then the restored
  # files into place. Returns the safety folder, or nil when there was
  # nothing to keep.
  defp swap(dir, work, names) do
    replaced =
      [@db, @db <> "-wal", @db <> "-shm", "uploads"] ++ Enum.filter(@optional, &(&1 in names))

    existing = Enum.filter(replaced, &File.exists?(Path.join(dir, &1)))

    kept =
      if existing != [] do
        stamp = DateTime.utc_now() |> Calendar.strftime("%Y%m%dT%H%M%SZ")
        kept = Path.join(dir, "before-restore-#{stamp}-#{random()}")
        File.mkdir_p!(kept)
        for name <- existing, do: File.rename!(Path.join(dir, name), Path.join(kept, name))
        kept
      end

    File.mkdir_p!(Path.join(work, "uploads"))

    for name <- [@db, "uploads" | Enum.filter(@optional, &(&1 in names))] do
      File.rename!(Path.join(work, name), Path.join(dir, name))
    end

    for name <- @optional,
        File.exists?(Path.join(dir, name)),
        do: File.chmod!(Path.join(dir, name), 0o600)

    kept
  end

  defp random, do: Base.encode16(:crypto.strong_rand_bytes(4), case: :lower)
end
