defmodule Techat.FileLock do
  @moduledoc """
  A lock held through an open file, for "is this still in use?" questions
  between processes: the serving app on its data folder
  (`Techat.ServingLock`) and a backup or restore on its staging folder
  (`Techat.Backup.Staging`).

  It is an exclusive SQLite lock on a small file. The operating system drops
  it when the process that holds it ends, however it ends, so a lock left by
  a crash or a kill is never mistaken for one in use.
  """

  @doc "Takes the lock on `path`. Returns `{:ok, handle}`, or `:busy` while someone holds it."
  def take(path) do
    {:ok, db} = Exqlite.Sqlite3.open(path)
    # `held?/1` has the file locked for the instant it looks: wait that out,
    # or a server could be refused its own folder by someone only asking.
    :ok = Exqlite.Sqlite3.execute(db, "PRAGMA busy_timeout = 250")
    :ok = Exqlite.Sqlite3.execute(db, "PRAGMA locking_mode = EXCLUSIVE")

    case Exqlite.Sqlite3.execute(db, "BEGIN EXCLUSIVE") do
      :ok ->
        {:ok, db}

      {:error, _busy} ->
        Exqlite.Sqlite3.close(db)
        :busy
    end
  end

  @doc "Lets go of a lock taken with `take/1`."
  def release(handle), do: Exqlite.Sqlite3.close(handle)

  @doc "True while someone holds the lock on `path`."
  def held?(path) do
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
end
