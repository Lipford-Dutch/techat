defmodule Techat.Accounts.SignInLimiter do
  @moduledoc """
  Counts failed sign-ins in fixed windows, in an ETS table, so guessing
  passwords is slow. Two kinds of key:

    * `{:pair, email_hash, address}`: one email from one address, limit 10.
      A success clears it.
    * `{:address, address}`: everything from one address, limit 50.

  There is no key for an email alone, so a stranger cannot lock someone out
  from elsewhere. Emails are keyed by a fixed-size hash, never their text,
  and the table has a row cap: when full, new keys are refused as rate
  limited rather than stored. Counts are lost on restart, which is fine.

  This is a GenServer only so that the table has an owner process that lives
  as long as the app and sweeps old windows once a minute; the counting itself
  happens in the caller through `:ets.update_counter/4`, which is atomic.
  """
  use GenServer

  @table __MODULE__
  @sweep_every :timer.minutes(1)

  @doc false
  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "The key for one email from one address. The email is normalised and hashed."
  def pair_key(email, address) when is_binary(email) and is_binary(address) do
    {:pair, :crypto.hash(:sha256, email |> String.trim() |> String.downcase()), address}
  end

  @doc "The key for everything from one address."
  def address_key(address) when is_binary(address), do: {:address, address}

  @doc """
  `:ok` when every key is under its limit, else `{:error, :rate_limited}`.
  Counts nothing. A key the table has no room for counts as limited.
  """
  def check(keys) when is_list(keys) do
    bucket = bucket()
    full? = full?()

    limited? =
      Enum.any?(keys, fn key ->
        case :ets.lookup(@table, {key, bucket}) do
          [{_, count}] -> count >= limit(key)
          [] -> full?
        end
      end)

    if limited?, do: {:error, :rate_limited}, else: :ok
  end

  @doc "Adds one failure to each key, unless the table is full and the key new."
  def fail(keys) when is_list(keys) do
    bucket = bucket()

    for key <- keys, :ets.member(@table, {key, bucket}) or not full?() do
      :ets.update_counter(@table, {key, bucket}, 1, {{key, bucket}, 0})
    end

    :ok
  end

  @doc "Forgets a key's failures, after a successful sign-in."
  def clear(key) do
    :ets.match_delete(@table, {{key, :_}, :_})
    :ok
  end

  @doc "Forgets every count. For tests."
  def reset, do: :ets.delete_all_objects(@table)

  @doc "How many rows the table holds."
  def size, do: :ets.info(@table, :size)

  defp full?, do: size() >= config(:max_rows, 100_000)
  defp bucket, do: div(System.system_time(:second), window_seconds())

  defp limit({:pair, _, _}), do: config(:per_pair, 10)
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
    :ets.select_delete(@table, [{{{:_, :"$1"}, :_}, [{:<, :"$1", bucket()}], [true]}])
    Process.send_after(self(), :sweep, @sweep_every)
    {:noreply, state}
  end
end
