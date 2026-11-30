defmodule Techat.Repo do
  use Ecto.Repo,
    otp_app: :techat,
    adapter: Ecto.Adapters.SQLite3

  @doc """
  Points the repo at the database file in the data folder (see `Techat.Data`),
  unless a `:database` is given when it starts: a second, unnamed repo on
  another file, as backup and restore use (`Techat.Backup.Database`).
  When the repo starts on a database not yet in WAL mode, one connection
  switches it before the pool opens.
  """
  @impl true
  def init(context, config) do
    path = config[:database] || Techat.Data.database_path!()
    if context == :supervisor, do: prepare_wal(path)
    {:ok, Keyword.put(config, :database, path)}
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
      File.mkdir_p!(Path.dirname(path))
      {:ok, db} = Exqlite.Sqlite3.open(path)

      try do
        :ok = Exqlite.Sqlite3.execute(db, "PRAGMA journal_mode = WAL")
      after
        Exqlite.Sqlite3.close(db)
      end
    end

    :ok
  end

  @doc false
  def wal?(path) do
    case File.open(path, [:read, :binary], &IO.binread(&1, 20)) do
      {:ok, <<"SQLite format 3", 0, _::binary-size(2), 2, 2>>} -> true
      _ -> false
    end
  end
end
