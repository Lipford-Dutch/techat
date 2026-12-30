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

  Only SQLite's own "it is locked" means that someone holds it. Whatever else
  goes wrong, a full disk for one, is `{:error, sentence}`: nothing is held,
  and the sentence says why. That includes a file this user can only read:
  SQLite then says yes to every request and locks nothing, so an owner checks
  that it can write the file, and that its lock is seen, before it has one.
  """

  alias Exqlite.Sqlite3

  # How often, and how long each time (ms), an owner tries to shut readers
  # out. Getting in takes them well under a millisecond. The time is what
  # SQLite may spend asleep between its tries, not a deadline: on the clock a
  # wait can last longer.
  @rounds 20
  @round_ms 100

  # What to do about a file of another user's.
  @owner "it must belong to the user techat runs as; chown gives it to them"

  # Reads the file, which is what a lock held alone prevents.
  @read "SELECT count(*) FROM sqlite_master"

  @doc """
  Takes the lock on `path`: `{:ok, handle}`, `:busy` while someone holds it,
  or `:unseen` when a reader that is stuck kept it from being seen as held;
  nothing is held then, and it can be tried again. `{:error, sentence}` when
  the file cannot be locked at all.
  """
  def take(path) do
    opened(path, fn db ->
      # The mode keeps what it has locked after a transaction ends.
      with :ok <- writable(path),
           :ok <- run(db, path, "PRAGMA busy_timeout = 0"),
           :ok <- run(db, path, "PRAGMA locking_mode = EXCLUSIVE"),
           :ok <- run(db, path, "BEGIN IMMEDIATE"),
           :ok <- run(db, path, "ROLLBACK"),
           :ok <- run(db, path, "PRAGMA busy_timeout = #{@round_ms}"),
           :ok <- shut_readers_out(db, path, @rounds),
           do: seen(path)
    end)
  end

  # Trying to have the file alone lets no new reader in, even while older
  # ones keep that from working. `state/1` says whether it came to that:
  # nobody else can be the reason, with the file reserved here.
  defp shut_readers_out(_db, _path, 0), do: :unseen

  defp shut_readers_out(db, path, rounds) do
    with :busy <- run(db, path, "BEGIN EXCLUSIVE") do
      case state(path) do
        :held -> :ok
        :free -> shut_readers_out(db, path, rounds - 1)
        {:error, sentence} -> {:error, sentence}
      end
    end
  end

  @doc """
  Shares the lock on `path` with any number of others: `{:ok, handle}`,
  `:busy` while someone holds it alone, or `{:error, sentence}`.
  """
  def share(path) do
    opened(path, fn db ->
      # An open read, kept until the handle closes.
      with :ok <- run(db, path, "PRAGMA busy_timeout = 0"),
           :ok <- run(db, path, "BEGIN"),
           do: run(db, path, @read)
    end)
  end

  @doc """
  Takes the lock on `path` with nobody sharing it: `{:ok, handle}`, `:busy`
  while anyone does, or holds it alone, or `{:error, sentence}`. Waits a
  moment for those who only ask (`held?/1`).
  """
  def take_alone(path) do
    opened(path, fn db ->
      with :ok <- writable(path),
           :ok <- run(db, path, "PRAGMA busy_timeout = 1000"),
           :ok <- run(db, path, "BEGIN EXCLUSIVE"),
           do: seen(path)
    end)
  end

  # Asked of the file itself: `seen/1` alone could take another owner's lock
  # for this one.
  defp writable(path) do
    case File.stat(path) do
      {:ok, %{access: access}} when access in [:write, :read_write] -> :ok
      _ -> {:error, "the lock file #{path} is not writable for this user (#{@owner})"}
    end
  end

  defp seen(path) do
    case state(path) do
      :held -> :ok
      :free -> {:error, "the lock file #{path} does not keep a lock"}
      {:error, sentence} -> {:error, sentence}
    end
  end

  @doc "Lets go of a lock taken here, alone or shared."
  def release(handle), do: Sqlite3.close(handle)

  @doc """
  True while someone holds the lock on `path`, and when that cannot be told
  (`state/1`), so nothing in use is taken for abandoned. Never keeps anyone
  from taking it, however often it is asked.
  """
  def held?(path), do: state(path) != :free

  @doc """
  `:held` while someone holds the lock on `path`, `:free` while nobody does,
  or `{:error, sentence}` when the file cannot be read.
  """
  def state(path) do
    if File.exists?(path) do
      asked =
        opened(path, fn db ->
          with :ok <- run(db, path, "PRAGMA busy_timeout = 0"), do: run(db, path, @read)
        end)

      case asked do
        {:ok, db} ->
          Sqlite3.close(db)
          :free

        :busy ->
          :held

        {:error, sentence} ->
          {:error, sentence}
      end
    else
      :free
    end
  end

  # `{:ok, db}` when `fun` got what it wanted; closed again when it did not.
  defp opened(path, fun) do
    case Sqlite3.open(path) do
      {:ok, db} ->
        case fun.(db) do
          :ok ->
            {:ok, db}

          refused ->
            Sqlite3.close(db)
            refused
        end

      {:error, reason} ->
        {:error, sentence(path, reason)}
    end
  end

  # SQLite gives its reasons as text; these are its words for SQLITE_BUSY.
  defp run(db, path, sql) do
    case Sqlite3.execute(db, sql) do
      :ok -> :ok
      {:error, "database is locked"} -> :busy
      {:error, reason} -> {:error, sentence(path, reason)}
    end
  end

  # What SQLite says when it cannot make a file or write to one, whatever the
  # reason: a full disk is one.
  @may_be_full [:database_open_failed, "unable to open database file", "disk I/O error"]

  @doc false
  def sentence(path, reason, full? \\ &Techat.Disk.full?/1) do
    cond do
      reason == "database or disk is full" or
          (reason in @may_be_full and full?.(Path.dirname(path))) ->
        "the disk that holds #{path} is full"

      reason == :database_open_failed ->
        "the lock file #{path} could not be opened (#{@owner})"

      true ->
        "the lock file #{path} could not be used (#{reason})"
    end
  end
end
