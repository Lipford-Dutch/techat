defmodule Techat.Limiter do
  @moduledoc """
  Counts things in fixed time windows in an ETS table, for rate limits. Each
  limit is its own table, named after the module that uses it
  (`Techat.Accounts.SignInLimiter`, `Techat.Chat.PostLimiter`), and each
  table has one owner process from this module, which sweeps old windows
  once a minute.

  Keys must be small and of fixed size (an id, a hash, an address), never
  text someone typed. A table has a row cap: when full, a new key is
  refused as limited rather than stored. Counts are lost on restart.

  The counting happens in the caller with `:ets.update_counter/4`, which is
  atomic, so two requests at once are both counted.
  """
  use GenServer

  @sweep_every :timer.minutes(1)

  @doc """
  Starts the owner of a table. Options: `:name` (the table and process
  name) and `:window` (a function returning the window length in seconds,
  read at each use so tests can change it).
  """
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.fetch!(opts, :name))
  end

  def child_spec(opts) do
    %{id: Keyword.fetch!(opts, :name), start: {__MODULE__, :start_link, [opts]}}
  end

  @doc """
  The count for `key` in the current window, plus the previous window's when
  `span` is 2. A span of 2 keeps any stretch of one window's length under the
  limit, at the cost of being stricter just after a busy window.
  """
  def count(table, key, window, span \\ 1) do
    bucket = bucket(window)

    Enum.reduce((bucket - span + 1)..bucket//1, 0, fn b, acc ->
      case :ets.lookup(table, {key, b}) do
        [{_, n}] -> acc + n
        [] -> acc
      end
    end)
  end

  @doc "True when the key has no row in the current window and the table is full."
  def refused_as_full?(table, key, window, max_rows) do
    not :ets.member(table, {key, bucket(window)}) and full?(table, max_rows)
  end

  @doc """
  Adds `amount` (one by default; bytes for a byte limit) to the key's
  current window and returns `:ok`, or `:full` without counting when the
  table is full and the key new.
  """
  def hit(table, key, window, max_rows, amount \\ 1) do
    bucket = bucket(window)

    if :ets.member(table, {key, bucket}) or not full?(table, max_rows) do
      :ets.update_counter(table, {key, bucket}, amount, {{key, bucket}, 0})
      :ok
    else
      :full
    end
  end

  @doc """
  Counts first so concurrent callers see each other's reservations. Undo
  this caller's amount if the count across the requested windows is too high.
  """
  def reserve(table, key, window, max_rows, limit, opts \\ []) do
    amount = Keyword.get(opts, :amount, 1)
    span = Keyword.get(opts, :span, 2)

    with :ok <- hit(table, key, window, max_rows, amount),
         true <- count(table, key, window, span) <= limit do
      :ok
    else
      :full ->
        refusal(opts, window)

      false ->
        unhit(table, key, window, amount)
        refusal(opts, window)
    end
  end

  defp refusal(opts, window) do
    case Keyword.get(opts, :error, :too_fast) do
      :retry_after -> {:error, window - rem(System.system_time(:second), window)}
      reason -> {:error, reason}
    end
  end

  @doc """
  Adds one to the key's current window only if its count is under `limit`,
  in one step, so of any number of callers at once no more than `limit` get
  `:ok`. `:limited` counts nothing; `:full` is as in `hit/5`.
  """
  def take(table, key, window, max_rows, limit) do
    row = {key, bucket(window)}

    if :ets.member(table, row) or not full?(table, max_rows) do
      # Two operations in one atomic update: read the count, then add one
      # but never past the limit.
      case :ets.update_counter(table, row, [{2, 0}, {2, 1, limit, limit}], {row, 0}) do
        [before, _] when before < limit -> :ok
        _ -> :limited
      end
    else
      :full
    end
  end

  @doc """
  Deletes every row of a window before the current one and returns how many
  it deleted. Only for a table read with a span of 1, which never reads
  them (`Techat.Accounts.SignInLimiter`).
  """
  def evict_old(table, window) do
    current = bucket(window)
    :ets.select_delete(table, [{{{:_, :"$1"}, :_}, [{:<, :"$1", current}], [true]}])
  end

  @doc "True when the key has a row in the current window."
  def row?(table, key, window), do: :ets.member(table, {key, bucket(window)})

  @doc "Takes back `amount` of a `hit/5` in the current window, never below zero."
  def unhit(table, key, window, amount \\ 1) do
    row = {key, bucket(window)}
    :ets.update_counter(table, row, {2, -amount, 0, 0}, {row, 0})
    # A row back at nothing goes, unless someone counted on it meanwhile.
    :ets.delete_object(table, {row, 0})
    :ok
  end

  @doc "Forgets every window of a key."
  def clear(table, key) do
    :ets.match_delete(table, {{key, :_}, :_})
    :ok
  end

  @doc "Forgets every count. For tests."
  def reset(table), do: :ets.delete_all_objects(table)

  @doc "How many rows the table holds."
  def size(table), do: :ets.info(table, :size)

  defp full?(table, max_rows), do: size(table) >= max_rows
  defp bucket(window), do: div(System.system_time(:second), window)

  @impl true
  def init(opts) do
    table = Keyword.fetch!(opts, :name)
    :ets.new(table, [:named_table, :public, :set, write_concurrency: true])
    Process.send_after(self(), :sweep, @sweep_every)
    {:ok, %{table: table, window: Keyword.fetch!(opts, :window)}}
  end

  # Keeps the current and the previous window, which a span of 2 reads.
  @impl true
  def handle_info(:sweep, %{table: table, window: window} = state) do
    oldest_kept = bucket(window.()) - 1
    :ets.select_delete(table, [{{{:_, :"$1"}, :_}, [{:<, :"$1", oldest_kept}], [true]}])
    Process.send_after(self(), :sweep, @sweep_every)
    {:noreply, state}
  end
end
