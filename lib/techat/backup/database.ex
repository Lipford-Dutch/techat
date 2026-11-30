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
  def latest_migration do
    Application.app_dir(:techat, "priv/repo/migrations")
    |> Path.join("*.exs")
    |> Path.wildcard()
    |> Enum.map(fn file -> file |> Path.basename() |> Integer.parse() |> elem(0) end)
    |> Enum.max(fn -> 0 end)
  end

  @doc """
  Runs `fun` with `Techat.Repo` pointed at the database file `path` in this
  process only (a second, unnamed repo), so context functions work on it.
  """
  def with_repo(path, fun) do
    {:ok, _} = Application.ensure_all_started(:ecto_sqlite3)

    {:ok, pid} =
      Techat.Repo.start_link(
        name: nil,
        database: path,
        pool: DBConnection.ConnectionPool,
        pool_size: 2,
        log: false
      )

    previous = Techat.Repo.put_dynamic_repo(pid)

    try do
      fun.(pid)
    after
      Techat.Repo.put_dynamic_repo(previous)
      Supervisor.stop(pid)
    end
  end

  @doc """
  Brings the database at `path` up to this version's schema, then rebuilds
  the search index if it is empty while messages exist. Returns
  `{:ok, migrations_run, messages_indexed}`.
  """
  def migrate(path) do
    with_repo(path, fn pid ->
      ran = Ecto.Migrator.run(Techat.Repo, :up, all: true, dynamic_repo: pid, log: false)
      %{rows: [[fts]]} = Techat.Repo.query!("SELECT count(*) FROM messages_fts")
      %{rows: [[messages]]} = Techat.Repo.query!("SELECT count(*) FROM messages")

      indexed =
        if fts == 0 and messages > 0 do
          {:ok, count} = Techat.Search.rebuild()
          count
        else
          0
        end

      {:ok, length(ran), indexed}
    end)
  end

  defp with_db(path, fun) do
    {:ok, db} = Exqlite.Sqlite3.open(path)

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
