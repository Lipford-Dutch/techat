defmodule Techat.FileLock do
  @moduledoc """
  A lock held through an open file, for "is this still in use?" questions
  between processes: the serving app on its data folder
  (`Techat.ServingLock`) and a backup or restore on its staging folder
  (`Techat.Backup.Staging`).

  It is a SQLite lock on a small file. The operating system drops it when
  the process that holds it ends, however it ends, so a lock left by a crash
  or a kill is never mistaken for one in use.

  Asking never gets in the way of taking. SQLite lets one connection reserve
  a file while others still read it, so:

  - `held?/1` only reads, which any number may do at once;
  - `take/1` owns the lock as soon as it has reserved the file, which only
    another owner can prevent. It then shuts readers out, and that is what
    the next `held?/1` runs into.
  """

  alias Exqlite.Sqlite3

  # How often, and how long each time (ms), a new owner waits for those
  # reading at that moment to finish. Each takes well under a millisecond.
  # The time is what SQLite may spend asleep between its tries, not a
  # deadline: on the clock a wait can last longer.
  @rounds 20
  @round_ms 100

  @doc "Takes the lock on `path`. Returns `{:ok, handle}`, or `:busy` while someone holds it."
  def take(path) do
    {:ok, db} = Sqlite3.open(path)
    :ok = Sqlite3.execute(db, "PRAGMA busy_timeout = 0")
    # Keeps what it has locked after a transaction ends.
    :ok = Sqlite3.execute(db, "PRAGMA locking_mode = EXCLUSIVE")

    case Sqlite3.execute(db, "BEGIN IMMEDIATE") do
      :ok ->
        :ok = Sqlite3.execute(db, "ROLLBACK")
        :ok = Sqlite3.execute(db, "PRAGMA busy_timeout = #{@round_ms}")
        shut_readers_out(db, path, @rounds)
        {:ok, db}

      {:error, _busy} ->
        Sqlite3.close(db)
        :busy
    end
  end

  # From its first try SQLite lets no new reader in, so this waits only for
  # those already there. One that never finishes (a process stopped while it
  # looked) does not matter: new ones are turned away all the same.
  defp shut_readers_out(db, path, rounds) do
    with {:error, _busy} <- Sqlite3.execute(db, "BEGIN EXCLUSIVE"),
         false <- held?(path),
         true <- rounds > 1 do
      shut_readers_out(db, path, rounds - 1)
    end
  end

  @doc "Lets go of a lock taken with `take/1`."
  def release(handle), do: Sqlite3.close(handle)

  @doc """
  True while someone holds the lock on `path`. Never keeps anyone from
  taking it, however often it is asked.
  """
  def held?(path) do
    if File.exists?(path) do
      {:ok, db} = Sqlite3.open(path)

      try do
        :ok = Sqlite3.execute(db, "PRAGMA busy_timeout = 0")
        Sqlite3.execute(db, "SELECT count(*) FROM sqlite_master") != :ok
      after
        Sqlite3.close(db)
      end
    else
      false
    end
  end
end
