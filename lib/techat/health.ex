defmodule Techat.Health do
  @moduledoc "Answers whether the app can reach its database."

  alias Techat.Repo

  @doc "Runs a trivial query. Returns `:ok` or `{:error, reason}`."
  def check do
    with {:ok, _result} <- Repo.query("SELECT 1"), do: :ok
  end
end
