defmodule Techat.Checkpointer do
  @moduledoc """
  Folds SQLite's write-ahead log back into the database file and empties it,
  once an hour (`PRAGMA wal_checkpoint(TRUNCATE)`). Without it, the text of
  a removed or edited message can stay readable in `techat.db-wal` until
  SQLite happens to reuse those frames.

  A GenServer only so the timer lives as long as the app; the work is one
  statement. A checkpoint that finds the database busy does what it can and
  the next one finishes.
  """
  use GenServer

  require Logger

  @doc false
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Runs a checkpoint now. Returns SQLite's answer: `[busy, log_frames, checkpointed]`."
  def checkpoint do
    %{rows: [row]} = Ecto.Adapters.SQL.query!(Techat.Repo, "PRAGMA wal_checkpoint(TRUNCATE)")
    row
  end

  @impl true
  def init(_opts) do
    schedule()
    {:ok, nil}
  end

  @impl true
  def handle_info(:checkpoint, state) do
    try do
      checkpoint()
    rescue
      error -> Logger.warning("WAL checkpoint failed: #{Exception.message(error)}")
    end

    schedule()
    {:noreply, state}
  end

  defp schedule do
    every = Application.get_env(:techat, __MODULE__, []) |> Keyword.get(:every, :timer.hours(1))
    Process.send_after(self(), :checkpoint, every)
  end
end
