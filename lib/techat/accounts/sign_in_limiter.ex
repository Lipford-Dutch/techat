defmodule Techat.Accounts.SignInLimiter do
  @moduledoc """
  Counts sign-in attempts per email and per address in fixed windows, in an
  ETS table, so guessing passwords is slow. Counts are lost on restart, which
  is fine for a limiter.

  This is a GenServer only so that the table has an owner process that lives
  as long as the app and sweeps old windows once a minute; the counting itself
  happens in the caller through `:ets.update_counter/4`, which is atomic.
  """
  use GenServer

  @table __MODULE__
  @sweep_every :timer.minutes(1)

  @doc false
  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc """
  Records one attempt for each key and returns `:ok`, or `{:error, :rate_limited}`
  when any key is over its limit for the current window. Keys are
  `{:email, email}` or `{:address, ip}`.
  """
  def hit(keys) when is_list(keys) do
    window = window_seconds()
    bucket = div(System.system_time(:second), window)

    over? =
      Enum.reduce(keys, false, fn key, over? ->
        count = :ets.update_counter(@table, {key, bucket}, 1, {{key, bucket}, 0})
        over? or count > limit(key)
      end)

    if over?, do: {:error, :rate_limited}, else: :ok
  end

  @doc "Forgets every count. For tests."
  def reset, do: :ets.delete_all_objects(@table)

  defp limit({:email, _}), do: config(:per_email, 10)
  defp limit({:address, _}), do: config(:per_address, 50)
  defp window_seconds, do: config(:window_seconds, 15 * 60)

  defp config(key, default) do
    :techat |> Application.get_env(__MODULE__, []) |> Keyword.get(key, default)
  end

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :public, :set, write_concurrency: true])
    Process.send_after(self(), :sweep, @sweep_every)
    {:ok, nil}
  end

  @impl true
  def handle_info(:sweep, state) do
    current = div(System.system_time(:second), window_seconds())
    :ets.select_delete(@table, [{{{:_, :"$1"}, :_}, [{:<, :"$1", current}], [true]}])
    Process.send_after(self(), :sweep, @sweep_every)
    {:noreply, state}
  end
end
