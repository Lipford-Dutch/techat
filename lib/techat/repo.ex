defmodule Techat.Repo do
  use Ecto.Repo,
    otp_app: :techat,
    adapter: Ecto.Adapters.SQLite3

  @doc """
  Points the repo at the database file in the data folder (see `Techat.Data`),
  unless a `:database` is given when it starts: a second, unnamed repo on
  another file, as backup and restore use (`Techat.Backup.Database`).
  When the repo starts on a new database, one connection switches it to WAL
  before the pool opens.
  """
  @impl true
  def init(context, config) do
    path = config[:database] || Techat.Data.database_path!()
    if context == :supervisor, do: prepare_new_database(path)
    {:ok, Keyword.put(config, :database, path)}
  end

  # Every pool connection asks for WAL as it connects. WAL mode is stored in
  # the file, but `mix ecto.create` leaves an empty file, so the first
  # connections all try to switch it at once. SQLite answers the loser
  # "database is locked" without waiting (it would deadlock), and the pool
  # logs an error and reconnects. Switching it here, alone, avoids the race.
  defp prepare_new_database(path) do
    if not File.exists?(path) or File.stat!(path).size == 0 do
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
end
