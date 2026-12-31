defmodule Techat.Backup.Database do
  @moduledoc """
  The SQLite work behind backup and restore, on a database file named by
  path rather than the app's own repo: a consistent copy of a live
  database, counts, an integrity check, and migrating a restored file.
  """

  @counted ~w(members rooms messages uploads)

  @doc """
  Copies the database at `source` to `dest` (a new file) with `VACUUM INTO`,
  which reads one consistent snapshot while the app keeps writing.
  """
  def snapshot(source, dest) do
    with_db(source, fn db ->
      :ok = Exqlite.Sqlite3.execute(db, "PRAGMA busy_timeout = 10000")
      {:ok, stmt} = Exqlite.Sqlite3.prepare(db, "VACUUM INTO ?1")

      try do
        :ok = Exqlite.Sqlite3.bind(stmt, [dest])

        case Exqlite.Sqlite3.step(db, stmt) do
          :done -> :ok
          {:error, reason} -> {:error, "the database could not be copied: #{reason}"}
        end
      after
        Exqlite.Sqlite3.release(db, stmt)
      end
    end)
  end

  @doc "Rows in the main tables that exist in the database at `path`."
  def counts(path) do
    with_db(path, fn db ->
      tables = MapSet.new(rows(db, "SELECT name FROM sqlite_master WHERE type = 'table'"), &hd/1)

      for table <- @counted, MapSet.member?(tables, table), into: %{} do
        [[count]] = rows(db, "SELECT count(*) FROM #{table}")
        {table, count}
      end
    end)
  end

  @doc "The newest migration the database at `path` has run, or 0."
  def schema_version(path) do
    with_db(path, fn db ->
      case rows(db, "SELECT max(version) FROM schema_migrations") do
        [[version]] when is_integer(version) -> version
        _ -> 0
      end
    end)
  rescue
    _ -> 0
  end

  @doc "True when SQLite's `PRAGMA integrity_check` finds nothing wrong."
  def intact?(path) do
    with_db(path, fn db -> rows(db, "PRAGMA integrity_check") == [["ok"]] end)
  rescue
    _ -> false
  end

  @doc "The newest migration this version of techat has."
  def latest_migration, do: Enum.max(migrations(), fn -> 0 end)

  @doc "The versions of every migration this version of techat has."
  def migrations do
    for file <- migration_files(migrations_folder()),
        do: file |> Path.basename() |> Integer.parse() |> elem(0)
  end

  defp migrations_folder, do: Application.app_dir(:techat, "priv/repo/migrations")
  defp migration_files(folder), do: Techat.Data.find(folder, "[0-9]*.exs")

  @doc """
  `:ok` when what Ecto would run is exactly the migrations in `folder` (this
  techat's own by default), or `{:error, sentence}`. Asked before anything
  opens the database.
  """
  def migrations_found(folder \\ migrations_folder()) do
    own = migration_files(folder)

    # As `Ecto.Migrator` looks them up.
    ecto =
      [as_pattern(folder), "**", "*.{ex,exs}"]
      |> Path.join()
      |> Path.wildcard()
      |> Enum.filter(&(Path.basename(&1) =~ ~r/^[+-]?[0-9]/))

    cond do
      own == [] ->
        {:error,
         "This install of techat is damaged: the database migrations that belong in " <>
           "#{folder} are not there. Install techat again."}

      Enum.sort(own) != Enum.sort(ecto) ->
        {:error,
         "This techat cannot use the database migrations in #{folder}, so it does not run. " <>
           "If a folder in that path has an unusual character in its name, such as a " <>
           "backslash, install techat in another one."}

      true ->
        :ok
    end
  end

  @doc """
  `folder` as a pattern for `Path.wildcard/1`, which is how Ecto reads it:
  each character that means something in one is given as `[[]`, `[{]`, `[*]`
  or `[?]`, which match just that character. Not as `\\[`: on Windows, where
  the desktop app runs a server, `Path.join/1` makes every backslash a slash.
  A backslash in the name itself cannot be given; `migrations_found/1` refuses
  such a folder.
  """
  def as_pattern(folder), do: String.replace(folder, ["[", "{", "*", "?"], &"[#{&1}]")

  @doc """
  Checks that the file at `path` is a whole techat database this version
  can take: SQLite's integrity check passes, and its newest migration is one
  this version knows. Returns `:ok` or `{:error, reason}`.
  """
  def check_techat(path) do
    with :ok <- migrations_found(),
         true <-
           intact?(path) || {:error, "its database is damaged (SQLite's integrity check fails)"},
         {:ok, version} <- migrated_to(path) do
      cond do
        version in migrations() ->
          :ok

        version > latest_migration() ->
          {:error, "it was made by a newer version of techat; update techat first"}

        true ->
          {:error, "its database is not one techat made"}
      end
    end
  end

  defp migrated_to(path) do
    with_db(path, fn db ->
      case rows(
             db,
             "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'schema_migrations'"
           ) do
        [_] ->
          case rows(db, "SELECT max(version) FROM schema_migrations") do
            [[version]] when is_integer(version) -> {:ok, version}
            _ -> {:error, "its database is not one techat made"}
          end

        [] ->
          {:error, "its database is not one techat made"}
      end
    end)
  rescue
    _ -> {:error, "its database is not one techat made"}
  end

  @doc "The stored names of every upload (and its thumbnail) the database at `path` has a row for."
  def upload_names(path) do
    with_db(path, fn db ->
      case rows(db, "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'uploads'") do
        [_] ->
          # A thumbnail (#102) is a stored file too, carried with its upload.
          thumbnails? =
            db
            |> rows("SELECT name FROM pragma_table_info('uploads') WHERE name = 'thumbnail_name'")
            |> Enum.any?()

          query =
            if thumbnails?,
              do:
                "SELECT stored_name FROM uploads UNION " <>
                  "SELECT thumbnail_name FROM uploads WHERE thumbnail_name IS NOT NULL " <>
                  "ORDER BY 1",
              else: "SELECT stored_name FROM uploads ORDER BY stored_name"

          db |> rows(query) |> Enum.map(&hd/1)

        [] ->
          []
      end
    end)
  end

  @close_timeout_ms 15_000

  @doc """
  Runs `fun` with `Techat.Repo` pointed at the database file `path` in this
  process only (a second, unnamed repo), so context functions work on it.

  Returns only once the repo's connection has closed the file, and with it
  folded the write-ahead log into the database and removed the `-wal` and
  `-shm` files: the file alone is then the whole database, to move or copy.
  Meant for a file nothing else has open (a restore's staging copy), since
  only the last connection to close does that.
  """
  def with_repo(path, fun) do
    {:ok, _} = Application.ensure_all_started(:ecto_sqlite3)

    {:ok, pid} =
      Techat.Repo.start_link(
        name: nil,
        database: path,
        pool: DBConnection.ConnectionPool,
        # One connection, so its close is the database's last: two closing
        # at once each see the other still open, and neither folds in the
        # write-ahead log or removes its files.
        pool_size: 1,
        log: false
      )

    previous = Techat.Repo.put_dynamic_repo(pid)

    try do
      fun.(pid)
    after
      Techat.Repo.put_dynamic_repo(previous)
      Supervisor.stop(pid)
      :erlang.garbage_collect()
      wait_closed(path, System.monotonic_time(:millisecond) + @close_timeout_ms)
    end
  end

  # Stopping the repo does not wait for SQLite to close the file. DBConnection
  # runs the connection under its own supervisor, which kills it after the
  # repo has gone, without its `disconnect`: SQLite's handle closes when the
  # runtime frees it, a moment after. And a handle closes only once every
  # statement on it is finalized (`sqlite3_close_v2`); DBConnection runs each
  # query in the calling process, so its statements are terms on this
  # process's heap until it is collected, which for a long-lived caller may
  # be never. So this process is collected, then the wait is for what SQLite
  # does as the database's last connection closes: it folds the write-ahead
  # log into the main file and removes `-wal` and `-shm`. (A
  # `wal_checkpoint(TRUNCATE)` alone, which `migrate/1` and a restore's pause
  # run too, makes the file whole but leaves those files and the handle open.)
  defp wait_closed(path, deadline) do
    cond do
      not File.exists?(path <> "-wal") and not File.exists?(path <> "-shm") ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        raise "the database #{path} was still open #{@close_timeout_ms} ms after its repo stopped"

      true ->
        Process.sleep(5)
        wait_closed(path, deadline)
    end
  end

  @doc """
  `Ecto.Migrator.run/3` for techat installed in any folder. Returns
  `{:ok, versions_run}`, or `{:error, sentence}` when `migrations_found/1`
  refuses, and then nothing has run, or when the database still lacks a
  migration afterwards: a run that found nothing to do is no success by itself.
  """
  def run_migrations(repo, direction, opts) do
    with :ok <- migrations_found() do
      ran = Ecto.Migrator.run(repo, as_pattern(migrations_folder()), direction, opts)
      known = migrations()

      case known -- Ecto.Migrator.migrated_versions(repo, opts) do
        [] ->
          {:ok, ran}

        missing ->
          {:error,
           "The database lacks #{length(missing)} of the #{length(known)} migrations of this " <>
             "techat, also after they were run, so techat does not run on it."}
      end
    end
  end

  @doc """
  Brings the database at `path` up to this version's schema, then rebuilds
  the search index if it is empty while messages exist. Returns
  `{:ok, migrations_run, messages_indexed}` or `{:error, sentence}`.
  """
  def migrate(path) do
    with_repo(path, fn pid ->
      with {:ok, ran} <-
             run_migrations(Techat.Repo, :up, all: true, dynamic_repo: pid, log: false) do
        %{rows: [[fts]]} = Techat.Repo.query!("SELECT count(*) FROM messages_fts")
        %{rows: [[messages]]} = Techat.Repo.query!("SELECT count(*) FROM messages")

        indexed =
          if fts == 0 and messages > 0 do
            {:ok, count} = Techat.Search.rebuild()
            count
          else
            0
          end

        # Everything into the main file, so the file alone is the database.
        Techat.Repo.query!("PRAGMA wal_checkpoint(TRUNCATE)")
        {:ok, length(ran), indexed}
      end
    end)
  end

  defp with_db(path, fun) do
    {:ok, db} = Exqlite.Sqlite3.open(path, mode: :readwrite)

    try do
      fun.(db)
    after
      Exqlite.Sqlite3.close(db)
    end
  end

  defp rows(db, sql) do
    {:ok, stmt} = Exqlite.Sqlite3.prepare(db, sql)

    try do
      {:ok, rows} = Exqlite.Sqlite3.fetch_all(db, stmt)
      rows
    after
      Exqlite.Sqlite3.release(db, stmt)
    end
  end
end
