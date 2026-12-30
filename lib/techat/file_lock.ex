defmodule Techat.FileLock do
  @moduledoc """
  A lock held through an open file, for "is this still in use?" questions
  between processes: the serving app on its data folder
  (`Techat.ServingLock`), a restore on it (`Techat.RestoreLock`) and a
  backup or restore on its staging folder (`Techat.Backup.Staging`).

  It is a SQLite lock on a small file. The operating system drops it when
  the process that holds it ends, however it ends, so a lock left by a crash
  or a kill is never mistaken for one in use.

  SQLite lets one connection reserve a file while others still read it, so
  asking and taking do not compete:

  - `held?/1` only reads, which any number may do at once;
  - `take/1` reserves the file, which only another owner can prevent, and
    then shuts readers out, which is what the next `held?/1` runs into.

  **"It is held" and "everyone can see that it is held" are one fact.**
  `take/1` succeeds only once new readers are shut out, in this process and
  in every other, and they stay so until the lock is let go. Readers who have
  finished getting in cannot prevent that, however long they stay. One that
  is stopped in the few instructions of getting in can, for as long as it is
  stopped: then `take/1` lets go again and says `:unseen`, since a restore
  could otherwise run beside a server it cannot see.
  """

  alias Exqlite.Sqlite3

  # How often, and how long each time (ms), an owner tries to shut readers
  # out. Getting in takes them well under a millisecond. The time is what
  # SQLite may spend asleep between its tries, not a deadline: on the clock a
  # wait can last longer.
  @rounds 20
  @round_ms 100

  @doc """
  Takes the lock on `path`: `{:ok, handle}`, `:busy` while someone holds it,
  or `:unseen` when a reader that is stuck kept it from being seen as held;
  nothing is held then, and it can be tried again.
  """
  def take(path) do
    {:ok, db} = Sqlite3.open(path)
    :ok = Sqlite3.execute(db, "PRAGMA busy_timeout = 0")
    # Keeps what it has locked after a transaction ends.
    :ok = Sqlite3.execute(db, "PRAGMA locking_mode = EXCLUSIVE")

    with :ok <- reserve(db),
         :ok <- shut_readers_out(db, path, @rounds) do
      {:ok, db}
    else
      refused ->
        Sqlite3.close(db)
        refused
    end
  end

  defp reserve(db) do
    case Sqlite3.execute(db, "BEGIN IMMEDIATE") do
      :ok ->
        :ok = Sqlite3.execute(db, "ROLLBACK")
        :ok = Sqlite3.execute(db, "PRAGMA busy_timeout = #{@round_ms}")

      {:error, _busy} ->
        :busy
    end
  end

  # Trying to have the file alone lets no new reader in, even while older
  # ones keep that from working. `held?/1` says whether it came to that:
  # nobody else can be the reason, with the file reserved here.
  defp shut_readers_out(_db, _path, 0), do: :unseen

  defp shut_readers_out(db, path, rounds) do
    if Sqlite3.execute(db, "BEGIN EXCLUSIVE") == :ok or held?(path),
      do: :ok,
      else: shut_readers_out(db, path, rounds - 1)
  end

  @doc """
  Shares the lock on `path` with any number of others: `{:ok, handle}`, or
  `:busy` while someone holds it alone.
  """
  def share(path) do
    {:ok, db} = Sqlite3.open(path)

    # An open read, kept until the handle closes.
    with :ok <- Sqlite3.execute(db, "PRAGMA busy_timeout = 0"),
         :ok <- Sqlite3.execute(db, "BEGIN"),
         :ok <- Sqlite3.execute(db, "SELECT count(*) FROM sqlite_master") do
      {:ok, db}
    else
      {:error, _busy} ->
        Sqlite3.close(db)
        :busy
    end
  end

  @doc """
  Takes the lock on `path` with nobody sharing it: `{:ok, handle}`, or
  `:busy` while anyone does, or holds it alone. Waits a moment for those who
  only ask (`held?/1`).
  """
  def take_alone(path) do
    {:ok, db} = Sqlite3.open(path)

    with :ok <- Sqlite3.execute(db, "PRAGMA busy_timeout = 1000"),
         :ok <- Sqlite3.execute(db, "BEGIN EXCLUSIVE") do
      {:ok, db}
    else
      {:error, _busy} ->
        Sqlite3.close(db)
        :busy
    end
  end

  @doc "Lets go of a lock taken here, alone or shared."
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
