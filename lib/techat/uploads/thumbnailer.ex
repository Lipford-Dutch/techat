defmodule Techat.Uploads.Thumbnailer do
  @moduledoc """
  The one worker that makes thumbnails (`Techat.Uploads.Thumbnails`). It
  keeps a short queue (`Techat.Uploads.Thumbnails.max_queue/0`) and makes
  one thumbnail at a time, so no request or LiveView process ever decodes
  an image and libvips never holds more than one in memory.

  The queue is fair between members: each member's images wait in a lane
  of their own, at most `Techat.Uploads.Thumbnails.max_queue_per_member/0`
  of them, and the worker takes from the lanes in turn, so one member
  posting many photos delays another's by one thumbnail at most. The
  backfill has a lane of its own. An image that finds the queue or its
  lane full gets no thumbnail for now (`queue_full`); when the worker next
  runs out of work it queues those again by itself.

  Each thumbnail is made in a job process linked to the worker, which is
  the only process that calls `Techat.Uploads.Thumbnails.Vips`. The worker
  traps exits, so a job that raises or is killed leaves the row saying
  `crashed` and the worker goes on with the next. A job that takes longer
  than `Techat.Uploads.Thumbnails.timeout_ms/0` is stopped: its libvips
  evaluation is killed (`Vix.Vips.Image.kill/1`), then the process.

  The worker holds the job's image (to stop it) and must let go of it: a
  libvips image is freed only when no process refers to it any more, and
  the image of a progressive JPEG keeps its whole decoder, about 3 bytes a
  pixel, until then. An idle GenServer collects its garbage rarely, so the
  worker collects its own after each job; without that, every progressive
  photo kept the server tens of megabytes bigger (#168).

  When the database is busy (another connection kept SQLite's write lock
  past the busy timeout) nothing is lost: the worker keeps what it could
  not save or announce, starts no other image, and tries again every
  `Techat.Uploads.Thumbnails.retry_ms/0` until it can, holding no lock and
  no connection in between.

  The database may also refuse or exit from under the worker (a test's
  sandbox, a database being restored): it logs that and goes on. If the
  worker dies all the same, its job dies with it (they are linked) and the
  supervisor starts a new one, which takes what was still `pending` back
  into its queue, except the image it was making when it died, marked
  `interrupted` (or announced, when its outcome was already saved). Only a
  server's start marks every image still `pending` `interrupted`, which
  only the backfill tries again: an image that brought the server down must
  not do it again at every start. A worker in any other VM (a command,
  `mix run`, `iex -S mix` beside a running server) makes the thumbnails it
  is given and leaves the server's rows alone.

  Whatever the outcome, the message is sent out again, so an open page
  swaps the placeholder for the thumbnail or for "No preview".
  """
  use GenServer

  require Logger

  alias Techat.Uploads.Thumbnails
  alias Techat.Uploads.Thumbnails.Vips

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Queues a thumbnail for an upload in the lane of the member who posted
  it. Returns at once.
  """
  def enqueue(upload_id, member_id),
    do: GenServer.cast(__MODULE__, {:enqueue, upload_id, {:member, member_id}})

  @doc """
  Makes a thumbnail for an upload through the backfill's lane and waits
  for it: `:made` or `{:none, reason}`.
  """
  def run(upload_id), do: GenServer.call(__MODULE__, {:run, upload_id}, :infinity)

  @impl true
  def init(_opts) do
    Process.flag(:trap_exit, true)
    :ok = Vips.setup()

    state = %{
      lanes: %{},
      turns: :queue.new(),
      waiting: 0,
      running: nil,
      # Some row may be `queue_full`: look when there is nothing to do.
      overflowed: false,
      # What the last worker left is still to be looked at.
      recover: true,
      # Outcomes not yet saved and announced, oldest first: `{step, from}`.
      unsettled: [],
      # The timer of the next try, while the database is busy.
      retry: nil
    }

    {:ok, state, {:continue, :recover}}
  end

  @impl true
  def handle_continue(:recover, state), do: {:noreply, state |> recover() |> next()}

  # After a job, with nothing of it left in the worker's state: frees the
  # image the worker held, and with it the decoder's memory.
  def handle_continue(:collect, state) do
    :erlang.garbage_collect()
    {:noreply, state}
  end

  @impl true
  def handle_cast({:enqueue, id, lane}, state), do: {:noreply, add(state, id, lane, nil)}

  @impl true
  def handle_call({:run, id}, from, state), do: {:noreply, add(state, id, :backfill, from)}

  @impl true
  def handle_info({:thumbnail_evaluating, pid, image}, %{running: %{pid: pid} = job} = state),
    do: {:noreply, %{state | running: %{job | image: image}}}

  def handle_info({:rendered, pid, result}, %{running: %{pid: pid} = job} = state) do
    # The file is written once, here; only its row waits for the database.
    result = with {:ok, thumbnail} <- result, do: Thumbnails.store(thumbnail)
    {:noreply, finish(state, {:save, job.id, result}), {:continue, :collect}}
  end

  def handle_info({:EXIT, pid, reason}, %{running: %{pid: pid} = job} = state) do
    Logger.warning("A thumbnail stopped (upload #{job.id}): #{inspect(reason)}")
    {:noreply, finish(state, {:save, job.id, {:error, :crashed}}), {:continue, :collect}}
  end

  def handle_info({:timeout, pid}, %{running: %{pid: pid} = job} = state) do
    if job.image, do: Vips.kill(job.image)
    Process.unlink(pid)
    Process.exit(pid, :kill)
    Logger.warning("A thumbnail took too long and was stopped (upload #{job.id})")
    {:noreply, finish(state, {:save, job.id, {:error, :timeout}}), {:continue, :collect}}
  end

  # The database was busy: what the last worker left first, then what could
  # not be saved, then the queue. The first to find it busy again sets the
  # timer again, and the rest wait with it.
  def handle_info(:retry, state),
    do: {:noreply, %{state | retry: nil} |> recover() |> settle() |> next()}

  # A job that already finished (its exit, or an image it sent late), or
  # its timer.
  def handle_info(_message, state), do: {:noreply, state, {:continue, :collect}}

  defp add(state, id, lane, from) do
    if room?(state, lane) do
      next(push(state, id, lane, from))
    else
      settle(%{state | overflowed: true}, {:save, id, {:error, :queue_full}}, from)
    end
  end

  defp room?(state, lane) do
    waiting = state.lanes |> Map.get(lane, :queue.new()) |> :queue.len()
    state.waiting < Thumbnails.max_queue() and waiting < Thumbnails.max_queue_per_member()
  end

  # A new lane takes its turn after the lanes already waiting.
  defp push(state, id, lane, from) do
    {lanes, turns} =
      case state.lanes do
        %{^lane => queue} ->
          {Map.put(state.lanes, lane, :queue.in({id, from}, queue)), state.turns}

        lanes ->
          {Map.put(lanes, lane, :queue.from_list([{id, from}])), :queue.in(lane, state.turns)}
      end

    %{state | lanes: lanes, turns: turns, waiting: state.waiting + 1}
  end

  # The next image from the lane whose turn it is; that lane goes to the
  # back of the line while it has more.
  defp pop(state) do
    case :queue.out(state.turns) do
      {:empty, _} ->
        :empty

      {{:value, lane}, turns} ->
        {{:value, item}, rest} = :queue.out(Map.fetch!(state.lanes, lane))

        {lanes, turns} =
          if :queue.is_empty(rest),
            do: {Map.delete(state.lanes, lane), turns},
            else: {Map.put(state.lanes, lane, rest), :queue.in(lane, turns)}

        {item, %{state | lanes: lanes, turns: turns, waiting: state.waiting - 1}}
    end
  end

  # Starts the next job when none is running. What can be decided without
  # libvips (a file gone, too much to decode) is decided here. With
  # nothing left, images that found the queue full are queued again. While
  # the database is busy nothing starts.
  defp next(%{running: nil, retry: nil} = state) do
    case pop(state) do
      :empty ->
        retry_overflowed(state)

      {{id, from}, popped} ->
        case safely(fn -> Thumbnails.plan(id) end) do
          # Still first in its lane at the next try.
          :busy ->
            retry_later(state)

          {:render, path, shown, target, budget} ->
            worker = self()

            pid =
              spawn_link(fn ->
                # In the job, so a test's handler can hold it there.
                :telemetry.execute([:techat, :thumbnail, :render], %{}, %{upload_id: id})

                send(
                  worker,
                  {:rendered, self(), Vips.render(path, shown, target, budget, worker)}
                )
              end)

            timer = Process.send_after(self(), {:timeout, pid}, Thumbnails.timeout_ms())
            :counters.put(in_flight(), 1, id)
            %{popped | running: %{id: id, pid: pid, from: from, timer: timer, image: nil}}

          {:none, reason} ->
            :counters.put(in_flight(), 1, id)
            popped |> settle({:save, id, {:error, reason}}, from) |> next()
        end
    end
  end

  defp next(state), do: state

  # Each row left `queue_full`, oldest first, into its member's lane while
  # there is room; any left over wait for the next time the worker is idle.
  defp retry_overflowed(%{overflowed: true} = state) do
    case safely(fn -> Thumbnails.queue_full(Thumbnails.max_queue()) end) do
      rows when is_list(rows) and rows != [] ->
        state =
          Enum.reduce(rows, %{state | overflowed: false}, fn {id, member_id}, state ->
            lane = {:member, member_id}

            if room?(state, lane),
              do: push(state, id, lane, nil),
              else: %{state | overflowed: true}
          end)

        # None fitted (a queue of no length): try again next time.
        if state.waiting > 0, do: next(state), else: state

      :busy ->
        retry_later(state)

      _ ->
        %{state | overflowed: false}
    end
  end

  defp retry_overflowed(state), do: state

  defp finish(%{running: job} = state, step) do
    Process.cancel_timer(job.timer)
    %{state | running: nil} |> settle(step, job.from) |> next()
  end

  # Saves an outcome on its row, then sends its message out again, after
  # whatever is still waiting for that; `from`, if any, is then answered.
  defp settle(state, step, from),
    do: settle(%{state | unsettled: state.unsettled ++ [{step, from}]})

  defp settle(%{retry: nil, unsettled: [{step, from} | rest]} = state) do
    case safely(fn -> take(step) end) do
      :busy ->
        retry_later(state)

      {:then, step} ->
        settle(%{state | unsettled: [{step, from} | rest]})

      outcome ->
        if from, do: GenServer.reply(from, outcome)
        settle(%{state | unsettled: rest})
    end
  end

  defp settle(%{retry: nil, running: nil} = state) do
    :counters.put(in_flight(), 1, 0)
    state
  end

  defp settle(state), do: state

  # One step of an outcome: the next one, or what to answer. A step may run
  # again after a busy database, so saving and announcing are apart: a row
  # already saved is only announced. A row with no thumbnail says why,
  # except when it is gone or has one.
  defp take({:save, id, {:ok, stored}}) do
    with :made <- Thumbnails.record(id, stored), do: {:then, {:announce, id, :made}}
  end

  defp take({:save, _id, {:error, reason}}) when reason in [:gone, :already_made],
    do: {:none, reason}

  defp take({:save, id, {:error, reason}}) do
    Thumbnails.mark_none(id, reason)
    {:then, {:announce, id, {:none, reason}}}
  end

  defp take({:announce, id, outcome}) do
    Thumbnails.announce(id)
    outcome
  end

  defp retry_later(%{retry: nil} = state),
    do: %{state | retry: Process.send_after(self(), :retry, Thumbnails.retry_ms())}

  # Rows the last worker queued and never finished, and those it had no
  # room for. At a server's start they are marked interrupted; when only
  # the worker restarted, they are queued again. A command or a script
  # run beside a server leaves the server's rows alone.
  defp recover(%{recover: true} = state) do
    case safely(&serving_lock/0) do
      :busy ->
        retry_later(state)

      lock when is_pid(lock) ->
        restarted? = :persistent_term.get({__MODULE__, :recovered_for}, nil) == lock

        case if(restarted?, do: requeue(state), else: interrupt(state)) do
          :busy ->
            retry_later(state)

          state ->
            :persistent_term.put({__MODULE__, :recovered_for}, lock)
            settle(state)
        end

      _ ->
        %{state | recover: false}
    end
  end

  defp recover(state), do: state

  # At a server's start: every row left `pending`, except what this worker
  # was given while it waited for the database.
  defp interrupt(state) do
    case safely(fn -> Thumbnails.mark_interrupted(queued(state)) end) do
      :busy -> :busy
      ids when is_list(ids) -> recovered(state, ids)
      _ -> recovered(state, [])
    end
  end

  # After a restart of the worker alone: what was `pending` goes back into
  # the queue, oldest first, except the image being made when the worker
  # died, which is marked interrupted for the backfill (or, when its outcome
  # was saved, only announced).
  defp requeue(state) do
    died = :counters.get(in_flight(), 1)

    with marked when marked != :busy <-
           safely(fn -> if died != 0, do: Thumbnails.mark_unfinished(died) end),
         rows when rows != :busy <- safely(fn -> Thumbnails.pending() end) do
      queued = queued(state)
      state = recovered(state, if(died == 0, do: [], else: [died]))

      for {id, member_id} <- if(is_list(rows), do: rows, else: []),
          id not in queued,
          reduce: state do
        state ->
          lane = {:member, member_id}

          if room?(state, lane) do
            push(state, id, lane, nil)
          else
            step = {:save, id, {:error, :queue_full}}
            %{state | overflowed: true, unsettled: state.unsettled ++ [{step, nil}]}
          end
      end
    end
  end

  # Recovered, with these rows, whose outcome is saved, still to announce.
  defp recovered(state, ids) do
    steps = for id <- ids, do: {{:announce, id, {:none, :interrupted}}, nil}
    %{state | recover: false, overflowed: true, unsettled: steps ++ state.unsettled}
  end

  defp queued(state) do
    waiting = for {_lane, queue} <- state.lanes, {id, _from} <- :queue.to_list(queue), do: id
    waiting ++ for {{_, id, _}, _from} <- state.unsettled, do: id
  end

  # The upload being made, 0 for none, where a worker that replaces a dead
  # one can read it: one counter for the VM, made by the first worker.
  defp in_flight do
    case :persistent_term.get({__MODULE__, :in_flight}, nil) do
      nil ->
        counter = :counters.new(1, [])
        :persistent_term.put({__MODULE__, :in_flight}, counter)
        counter

      counter ->
        counter
    end
  end

  # A server's worker: this VM holds the data folder (`Techat.ServingLock`
  # runs only in a server), it is not a command, thumbnails are on, and
  # the database has been migrated to have them.
  defp serving_lock do
    with false <- Application.get_env(:techat, :tool, false),
         true <- Thumbnails.auto?(),
         lock when is_pid(lock) <- Process.whereis(Techat.ServingLock),
         true <- Thumbnails.migrated?() do
      lock
    else
      _ -> nil
    end
  end

  # The database may refuse or exit (a test's sandbox, a database being
  # restored, a connection whose owner died under a preload): the worker
  # keeps going. `:busy` when it only has to be asked again.
  defp safely(fun) do
    fun.()
  rescue
    error ->
      Logger.warning("Thumbnails: #{Exception.message(error)}")
      if busy?(error), do: :busy, else: {:none, :gone}
  catch
    :exit, reason ->
      Logger.warning("Thumbnails: #{Exception.format_exit(reason)}")
      if busy?(reason), do: :busy, else: {:none, :gone}
  end

  # SQLite's write lock was not free in time, or no connection of the pool
  # was (each may be waiting for that lock). A preload's task that met
  # either exits with the error inside its reason.
  defp busy?(%Exqlite.Error{message: message}),
    do: message in ["Database busy", "Database is busy", "database is locked"]

  defp busy?(%DBConnection.ConnectionError{}), do: true
  defp busy?({reason, _where}), do: busy?(reason)
  defp busy?(_reason), do: false
end
