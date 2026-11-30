defmodule Techat.ServingLock do
  @moduledoc """
  Marks the data folder as in use by a running server, so a restore can
  refuse to replace it underneath the app and a second server cannot start
  on the same folder.

  The server holds an exclusive SQLite lock on `serving.lock` in the data
  folder for as long as it runs. The operating system drops the lock when
  the process ends, however it ends, so there is never a stale marker to
  clean up. A GenServer only so the open file lives as long as the app.
  """
  use GenServer

  @file_name "serving.lock"

  @doc """
  Takes the lock on the data folder (`:dir`, by default `Techat.Data.dir!/0`),
  then runs `:on_lock`. Refuses to start while another server holds it.
  """
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, Keyword.take(opts, [:name]))

  @doc "The lock file in the data folder `dir`."
  def path(dir), do: Path.join(dir, @file_name)

  @doc "True while a running server holds the lock on the data folder `dir`."
  def held?(dir) do
    path = path(dir)

    if File.exists?(path) do
      {:ok, db} = Exqlite.Sqlite3.open(path)

      try do
        :ok = Exqlite.Sqlite3.execute(db, "PRAGMA busy_timeout = 0")

        case Exqlite.Sqlite3.execute(db, "BEGIN EXCLUSIVE") do
          :ok ->
            Exqlite.Sqlite3.execute(db, "ROLLBACK")
            false

          {:error, _busy} ->
            true
        end
      after
        Exqlite.Sqlite3.close(db)
      end
    else
      false
    end
  end

  # Takes the lock, then runs `:on_lock` (what the server clears at start),
  # so a second server never touches the folder of one already running.
  @impl true
  def init(opts) do
    dir = opts[:dir] || Techat.Data.dir!()
    {:ok, db} = Exqlite.Sqlite3.open(path(dir))
    :ok = Exqlite.Sqlite3.execute(db, "PRAGMA busy_timeout = 0")
    :ok = Exqlite.Sqlite3.execute(db, "PRAGMA locking_mode = EXCLUSIVE")

    case Exqlite.Sqlite3.execute(db, "BEGIN EXCLUSIVE") do
      :ok ->
        # So `terminate/2` runs, and lets go at once, when the app stops.
        Process.flag(:trap_exit, true)
        if on_lock = opts[:on_lock], do: on_lock.()
        {:ok, db}

      {:error, _busy} ->
        Exqlite.Sqlite3.close(db)
        {:stop, "another techat server is already using the data folder #{dir}"}
    end
  end

  @impl true
  def terminate(_reason, db), do: Exqlite.Sqlite3.close(db)
end
