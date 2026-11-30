defmodule Techat.Uploads.Sweeper do
  @moduledoc """
  Runs `Techat.Uploads.sweep/1` once an hour, so a file left by a failed or
  interrupted upload does not stay on disk. Like `Techat.Checkpointer`, a
  GenServer only so the timer lives as long as the app.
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
      Techat.Uploads.sweep()
    rescue
      error -> Logger.warning("Upload sweep failed: #{Exception.message(error)}")
    end

    schedule()
    {:noreply, state}
  end

  defp schedule do
    every = Application.get_env(:techat, __MODULE__, []) |> Keyword.get(:every, :timer.hours(1))
    Process.send_after(self(), :sweep, every)
  end
end
