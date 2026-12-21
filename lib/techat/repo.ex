defmodule Techat.Repo do
  use Ecto.Repo,
    otp_app: :techat,
    adapter: Ecto.Adapters.SQLite3

  @doc """
  Points the repo at the database file in the data folder (see `Techat.Data`),
  unless a `:database` is given when it starts: a second, unnamed repo on
  another file, as backup and restore use (`Techat.Backup.Database`).
  When the repo starts on a database not yet in WAL mode, one connection
  switches it before the pool opens; one a newer techat has migrated is
  refused first (`Techat.SchemaCheck`).
  """
  @impl true
  def init(context, config) do
    path = config[:database] || Techat.Data.database_path!()

    if context == :supervisor do
      # The app's own database, which a newer techat may have migrated:
      # refused before anything writes to it (`Techat.SchemaCheck`). A
      # second repo on another file (backup and restore) checks its own.
      if is_nil(config[:database]), do: Techat.SchemaCheck.check!(path)
      writable!(Path.dirname(path))
      prepare_wal(path)
    end

    {:ok, Keyword.put(config, :database, path)}
  end

  # SQLite writes the database, its WAL and its shared-memory file in the
  # same folder. A folder that cannot be written stops the start here with
  # a sentence, as a bad setting does in config/runtime.exs, rather than
  # with a match error from the first open.
  defp writable!(dir) do
    probe = Path.join(dir, ".write-check-#{System.unique_integer([:positive])}")

    with :ok <- File.mkdir_p(dir), :ok <- File.write(probe, "") do
      File.rm(probe)
    else
      {:error, reason} -> raise not_writable(dir, reason)
    end
  end

  defp not_writable(dir, reason) do
    "techat cannot write to #{dir} (#{:file.format_error(reason)}), where its database lives; " <>
      "TECHAT_DATA must name a folder the user running techat can write, " <>
      "for example TECHAT_DATA=/var/lib/techat."
  end

  # Every pool connection asks for WAL as it connects. WAL mode is stored in
  # the file, but `mix ecto.create` leaves an empty file and a backup's
  # copy (made by `VACUUM INTO`) is in rollback-journal mode, so the first
  # connections all try to switch it at once. SQLite answers the loser
  # "database is locked" without waiting (it would deadlock), and the pool
  # logs an error and reconnects: a restore printed that error and then
  # succeeded. Switching it here, alone, avoids the race. A file already in
  # WAL mode (bytes 18 and 19 of its header are 2) is not opened at all.
  defp prepare_wal(path) do
    if not wal?(path) do
      db =
        case Exqlite.Sqlite3.open(path) do
          {:ok, db} -> db
          {:error, reason} -> raise cannot_open(path, reason)
        end

      try do
        with {:error, reason} <- Exqlite.Sqlite3.execute(db, "PRAGMA journal_mode = WAL") do
          raise cannot_open(path, reason)
        end
      after
        Exqlite.Sqlite3.close(db)
      end
    end

    :ok
  end

  defp cannot_open(path, reason) do
    "techat cannot open its database #{path} for writing (#{inspect(reason)}); " <>
      "the file and the folder TECHAT_DATA names must belong to the user running techat."
  end

  @doc false
  def wal?(path) do
    case File.open(path, [:read, :binary], &IO.binread(&1, 20)) do
      {:ok, <<"SQLite format 3", 0, _::binary-size(2), 2, 2>>} -> true
      _ -> false
    end
  end
end
