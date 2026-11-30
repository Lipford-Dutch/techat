defmodule Techat.Push.Outbox do
  @moduledoc """
  Sends notifications fairly: one send in flight per person at a time, at
  most 50 people at once. A job is one conversation's notification for
  one person (`Techat.Push.Delivery` builds and sends it). A job for a
  person who already has a send in flight waits with their other jobs, and
  a later job for the same conversation joins it, adding its count; when
  the send in flight ends, the next one starts with everything that waited.
  So one person whose push service hangs holds one slot, never more, and
  everyone else's notifications go on. When all slots are busy, people wait
  in turn for the next free one.

  Nothing is dropped while there is room to wait. Past
  10,000 people waiting, a new job is dropped and counted, and the count
  is logged once a minute.

  A GenServer, so the slots and the queue change one message at a time. It
  also owns the table of devices on hold (`Techat.Push.Holds`).
  """
  use GenServer
  require Logger

  @max_running 50
  @max_waiting_people 10_000
  @report_every :timer.minutes(1)

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc """
  Queues a job for a person: a map with its `:conversation`, its `:count`,
  and either a `:target` and `:show_text` (`Techat.Push.Payload.build/3`) or
  a ready `:payload`, and optionally the one `:device_id` to send to.
  """
  def enqueue(member_id, %{conversation: _, count: _} = job) when is_integer(member_id),
    do: GenServer.cast(__MODULE__, {:enqueue, member_id, job})

  @doc "Counts notifications dropped elsewhere (the fan-out's queue was full)."
  def dropped(count), do: GenServer.cast(__MODULE__, {:dropped, count})

  @doc "How many sends are in flight and how many people wait. For tests and a look in iex."
  def stats, do: GenServer.call(__MODULE__, :stats)

  @impl true
  def init(nil) do
    Techat.Push.Holds.create_table()
    Process.send_after(self(), :report, @report_every)
    {:ok, %{running: %{}, pending: %{}, waiting: :queue.new(), dropped: 0}}
  end

  @impl true
  def handle_cast({:enqueue, member_id, job}, state) do
    cond do
      Map.has_key?(state.pending, member_id) or Map.has_key?(state.running, member_id) or
          map_size(state.pending) < @max_waiting_people ->
        jobs = Map.get(state.pending, member_id, %{})
        jobs = Map.update(jobs, job.conversation, job, &%{job | count: &1.count + job.count})
        state = %{state | pending: Map.put(state.pending, member_id, jobs)}
        {:noreply, state |> schedule(member_id) |> fill()}

      true ->
        {:noreply, %{state | dropped: state.dropped + 1}}
    end
  end

  def handle_cast({:dropped, count}, state),
    do: {:noreply, %{state | dropped: state.dropped + count}}

  @impl true
  def handle_call(:stats, _from, state) do
    {:reply,
     %{
       running: map_size(state.running),
       waiting: :queue.len(state.waiting),
       dropped: state.dropped
     }, state}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case Enum.find(state.running, fn {_member, r} -> r == ref end) do
      {member_id, _} ->
        state = %{state | running: Map.delete(state.running, member_id)}
        {:noreply, state |> schedule(member_id) |> fill()}

      nil ->
        {:noreply, state}
    end
  end

  def handle_info(:report, state) do
    if state.dropped > 0 do
      Logger.warning(
        "#{state.dropped} notifications were dropped in the last minute: too many were waiting to be sent."
      )
    end

    Process.send_after(self(), :report, @report_every)
    {:noreply, %{state | dropped: 0}}
  end

  # A person with jobs and nothing in flight joins the end of the queue.
  defp schedule(state, member_id) do
    cond do
      Map.has_key?(state.running, member_id) -> state
      not Map.has_key?(state.pending, member_id) -> state
      :queue.member(member_id, state.waiting) -> state
      true -> %{state | waiting: :queue.in(member_id, state.waiting)}
    end
  end

  # Starts sends for the people at the front of the queue while slots are free.
  defp fill(state) do
    with true <- map_size(state.running) < @max_running,
         {{:value, member_id}, waiting} <- :queue.out(state.waiting) do
      state = %{state | waiting: waiting}
      {jobs, pending} = Map.pop(state.pending, member_id, %{})

      {:ok, pid} =
        Task.Supervisor.start_child(Techat.Push.Tasks, fn ->
          Techat.Push.Delivery.run(member_id, Map.values(jobs))
        end)

      ref = Process.monitor(pid)
      fill(%{state | pending: pending, running: Map.put(state.running, member_id, ref)})
    else
      _ -> state
    end
  end
end
