defmodule Techat.Push.Throttle do
  @moduledoc """
  At most one push per conversation per person in any 30 seconds. A
  conversation is a room, a thread, a question or a work request. What
  arrives inside the window is counted, not sent, and the next push for
  that conversation says how many it stands for. The browser shows it in
  place of the last one (they share a tag), so a burst of ten messages is
  one notification.

  A GenServer, so two pushes for one conversation at the same moment are
  decided one after the other. Its state is an ETS table keyed by member id
  and a conversation of fixed size (`{:room, id}` and the like), swept once
  a minute and capped in rows.
  """
  use GenServer

  @window_ms 30_000
  @max_rows 100_000

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc """
  Asks to push to `member_id` about `conversation` at `now` (monotonic
  milliseconds): `{:send, count}`,
  where count is this event and those held back since the last push, or
  `:hold` when one was sent within the window.
  """
  def take(member_id, conversation, now \\ System.monotonic_time(:millisecond))
      when is_integer(member_id) and is_tuple(conversation),
      do: GenServer.call(__MODULE__, {:take, {member_id, conversation}, now})

  @doc "Forgets everything. For tests."
  def reset, do: GenServer.call(__MODULE__, :reset)

  @impl true
  def init(nil) do
    table = :ets.new(__MODULE__, [:set, :private])
    schedule_sweep()
    {:ok, table}
  end

  @impl true
  def handle_call({:take, key, now}, _from, table) do
    reply =
      case :ets.lookup(table, key) do
        [{^key, sent_at, held}] when now - sent_at < @window_ms ->
          :ets.insert(table, {key, sent_at, held + 1})
          :hold

        [{^key, _sent_at, held}] ->
          :ets.insert(table, {key, now, 0})
          {:send, held + 1}

        [] ->
          if :ets.info(table, :size) < @max_rows, do: :ets.insert(table, {key, now, 0})
          {:send, 1}
      end

    {:reply, reply, table}
  end

  def handle_call(:reset, _from, table) do
    :ets.delete_all_objects(table)
    {:reply, :ok, table}
  end

  # A row past its window with nothing held back says nothing any more, and
  # a count held back for an hour is too old to report.
  @impl true
  def handle_info(:sweep, table) do
    now = System.monotonic_time(:millisecond)
    :ets.select_delete(table, [{{:_, :"$1", 0}, [{:<, :"$1", now - @window_ms}], [true]}])
    :ets.select_delete(table, [{{:_, :"$1", :_}, [{:<, :"$1", now - :timer.hours(1)}], [true]}])
    schedule_sweep()
    {:noreply, table}
  end

  defp schedule_sweep, do: Process.send_after(self(), :sweep, :timer.minutes(1))
end
