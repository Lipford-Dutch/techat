defmodule Techat.Retention.Sweeper do
  @moduledoc """
  Runs `sweep/1` once an hour (`:every` under this module in the config),
  pruning expired webhook deliveries (`Techat.Webhooks.Pruning`) and Link
  outbox and activity rows (`Techat.Link.Pruning`). At server startup, marks
  any webhook deliveries left `pending` by a restart as failed so they can
  be retried. A GenServer only so the timer lives as long as the app; a
  failed sweep is logged and the next one runs.
  """
  use GenServer

  require Logger

  @doc false
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Runs all retention pruners as of `now`."
  def sweep(now \\ DateTime.utc_now(:second)) do
    %{
      webhooks: Techat.Webhooks.Pruning.prune(now),
      link: Techat.Link.Pruning.prune(now)
    }
  end

  @impl true
  def init(_opts) do
    if Phoenix.Endpoint.server?(:techat, TechatWeb.Endpoint) do
      try do
        Techat.Webhooks.fail_interrupted_deliveries()
      rescue
        error ->
          Logger.warning(
            "Could not mark interrupted webhook deliveries: #{Exception.message(error)}"
          )
      end
    end

    schedule()
    {:ok, nil}
  end

  @impl true
  def handle_info(:sweep, state) do
    try do
      sweep()
    rescue
      error -> Logger.warning("Retention sweep failed: #{Exception.message(error)}")
    end

    schedule()
    {:noreply, state}
  end

  defp schedule do
    every = Application.get_env(:techat, __MODULE__, []) |> Keyword.get(:every, :timer.hours(1))
    Process.send_after(self(), :sweep, every)
  end
end
