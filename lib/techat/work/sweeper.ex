defmodule Techat.Work.Sweeper do
  @moduledoc """
  Runs `Techat.Work.Timeouts.sweep/1` every 15 seconds (`:every` under this
  module in the config), so work that was taken and never started, or ran
  too long, does not stay open. A GenServer only so the timer lives as
  long as the app; a failed sweep is logged and the next one runs.
  """
  use GenServer

  require Logger

  @doc false
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    schedule()
    {:ok, nil}
  end

  @impl true
  def handle_info(:sweep, state) do
    try do
      Techat.Work.Timeouts.sweep()
    rescue
      error -> Logger.warning("Work sweep failed: #{Exception.message(error)}")
    end

    schedule()
    {:noreply, state}
  end

  defp schedule do
    every =
      Application.get_env(:techat, __MODULE__, []) |> Keyword.get(:every, :timer.seconds(15))

    Process.send_after(self(), :sweep, every)
  end
end
