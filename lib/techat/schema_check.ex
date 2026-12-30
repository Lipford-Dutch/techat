defmodule Techat.SchemaCheck do
  @moduledoc """
  Refuses a data folder that a newer techat has migrated. Each techat
  knows the migrations it ships (`priv/repo/migrations`); a database whose
  `schema_migrations` holds a later one was last opened by a newer techat,
  and this one would run against tables it does not know. That happens
  after rolling back a Docker image, or opening a desktop workspace with an
  older app.

  `check/1` runs before anything else touches the database: before the
  server migrates or serves (`Techat.Application`, `Techat.Repo`), and
  before any `techatctl` command that opens the database
  (`Techat.Release`). It only reads, through a read-only connection, so a
  refused start writes nothing.
  """

  alias Techat.Backup.Database

  @doc """
  `:ok` when the database at `path` (the data folder's own by default) is at
  or behind the newest migration this techat ships, or does not exist yet;
  `{:error, sentence}` when it is ahead, or when this techat cannot use its
  own migrations.
  """
  def check(path \\ nil) do
    path = path || Techat.Data.database_path!()

    with :ok <- Database.migrations_found() do
      known = Database.latest_migration()

      case database_version(path) do
        version when is_integer(version) and version > known -> {:error, sentence(version, known)}
        _ -> :ok
      end
    end
  end

  @doc "Raises with the sentence when `check/1` refuses."
  def check!(path \\ nil) do
    with {:error, sentence} <- check(path), do: raise(sentence)
  end

  @doc """
  What a refused server start prints, on standard error, as its last line
  before it exits 1: `refusal_marker/0` and then the sentence. The desktop
  app looks for the marker, not the words, to show the sentence in its
  window (#150).
  """
  def print_refusal(sentence) when is_binary(sentence),
    do: IO.puts(:stderr, refusal_marker() <> sentence)

  @doc "The stable start of a refused server start's last line."
  def refusal_marker, do: "techat: refused: "

  @doc "What a refused start says."
  def sentence(version, known) do
    "This data folder was last opened by a newer techat (its database is at #{version}, " <>
      "this techat knows up to #{known}). Install that version or newer, or restore a " <>
      "backup taken before the update; `techatctl backup` still works here, to keep a copy " <>
      "of this folder first."
  end

  # The newest migration the database has run, or nil when there is no
  # database or no migrations table yet.
  defp database_version(path) do
    if File.exists?(path) do
      {:ok, db} = Exqlite.Sqlite3.open(source(path), mode: :readonly)

      try do
        query(db, "SELECT max(version) FROM schema_migrations")
      after
        Exqlite.Sqlite3.close(db)
      end
    end
  end

  # A read-only connection to a database in WAL mode makes its `-wal` and
  # `-shm` files when they are not there. With no `-wal` file, everything is
  # in the main file, so it is opened as immutable, which makes neither;
  # with one, those files exist already and are read as they are.
  defp source(path) do
    if File.exists?(path <> "-wal"), do: path, else: uri(path) <> "?immutable=1"
  end

  # A file URI as SQLite reads it: `file:///C:/...` on Windows, `file:///...`
  # elsewhere, with `%`, `?`, `#` and anything else unusual escaped.
  @doc false
  def uri(path) do
    path = path |> Path.expand() |> String.replace("\\", "/")
    path = if String.starts_with?(path, "/"), do: path, else: "/" <> path
    "file://" <> URI.encode(path, &(&1 in [?/, ?:] or URI.char_unreserved?(&1)))
  end

  defp query(db, sql) do
    case Exqlite.Sqlite3.prepare(db, sql) do
      {:ok, stmt} ->
        try do
          case Exqlite.Sqlite3.fetch_all(db, stmt) do
            {:ok, [[version]]} when is_integer(version) -> version
            _ -> nil
          end
        after
          Exqlite.Sqlite3.release(db, stmt)
        end

      {:error, _no_table} ->
        nil
    end
  end
end
