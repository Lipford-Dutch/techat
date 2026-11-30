defmodule Techat.Repo do
  use Ecto.Repo,
    otp_app: :techat,
    adapter: Ecto.Adapters.SQLite3

  @doc "Points the repo at the database file in the data folder (see `Techat.Data`)."
  @impl true
  def init(_context, config) do
    {:ok, Keyword.put(config, :database, Techat.Data.database_path!())}
  end
end
