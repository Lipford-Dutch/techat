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
  runs out of work it queues those again by itself, a batch at a time until
  none is left.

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
  past the busy timeout, or every connection of the pool was waiting for
  it) nothing is lost: the worker keeps the one outcome it could not save
  or announce, starts no other image, and tries again after
  `Techat.Uploads.Thumbnails.retry_ms/0`, waiting twice as long each time
  up to `max_retry_ms/0`. It holds no lock and no connection in between.
  Images that find the queue full meanwhile stay `pending` on disk, not in
  memory, and a server's worker reads them back like those marked
  `queue_full` (in any other VM they wait for the server or the backfill).

  Any other database error (a full disk, a damaged file) may never clear, so
  it is logged and that outcome is dropped, so the queue goes on; the row
  keeps what it said. A server's worker looks for such rows, `pending` or
  `queue_full`, every `Techat.Uploads.Thumbnails.rescan_ms/0` and makes them
  then, each at most once a round, so nothing waits for a restart.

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
      # Rows after this id may have found the queue full: look when there
      # is nothing to do. `nil` when there are none.
      rescan: nil,
      # A server's worker, which also owns the rows still `pending`.
      serving: false,
      # What the last worker left is still to be looked at: `true`, or
      # `{:until, id}` once the last id it may have left is known, then
      # `false`.
      recover: true,
      # Outcomes not yet saved and announced, oldest first: `{step, from}`.
      unsettled: [],
      # The images done with last, newest first, as many as a batch.
      recent: [],
      # The timer of the next try, while the database is busy, and how long
      # the one after that waits.
      retry: nil,
      delay: nil,
      # Whether a server's worker has its timer for looking again.
      looking: false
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
  def handle_cast({:enqueue, id, lane}, state),
    do: {:noreply, state |> posted(id) |> add(id, lane, nil)}

  @impl true
  def handle_call({:run, id}, from, state), do: {:noreply, add(state, id, :backfill, from)}

  @impl true
  def handle_info({:thumbnail_evaluating, pid, image}, %{running: %{pid: pid} = job} = state),
    do: {:noreply, %{state | running: %{job | image: image}}}

  def handle_info({:rendered, pid, result}, %{running: %{pid: pid} = job} = state),
    do: {:noreply, finish(state, {:save, job.id, result}), {:continue, :collect}}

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

  # Rows an error left without an outcome, once what the last server left is
  # told apart from them.
  def handle_info(:look_again, state) do
    state = if state.recover == false, do: %{state | rescan: 0}, else: recover(state)
    {:noreply, state |> look_later() |> next()}
  end

  # A job that already finished (its exit, or an image it sent late), or
  # its timer.
  def handle_info(_message, state), do: {:noreply, state, {:continue, :collect}}

  # An image posted before the worker could look at what the last one left
  # is not part of that, nor is any after it.
  defp posted(%{recover: true} = state, id), do: %{state | recover: {:until, id - 1}}

  defp posted(%{recover: {:until, last}} = state, id),
    do: %{state | recover: {:until, min(last, id - 1)}}

  defp posted(state, _id), do: state

  # An image the worker already has, or had, is not queued twice: a batch
  # read from the database may hold one whose message to the worker came
  # later.
  defp add(state, id, lane, from) do
    cond do
      from == nil and has?(state, id) ->
        state

      room?(state, lane) ->
        next(push(state, id, lane, from))

      # Not worth asking a busy database: a row left `pending` is read back.
      state.retry != nil ->
        if from, do: GenServer.reply(from, {:none, :queue_full})
        rescan_from(state, id)

      true ->
        state |> rescan_from(id) |> settle({:save, id, {:error, :queue_full}}, from)
    end
  end

  defp has?(state, id) do
    (state.running != nil and state.running.id == id) or id in state.recent or
      Enum.any?(state.unsettled, fn {{_, unsettled, _}, _} -> unsettled == id end) or
      Enum.any?(state.lanes, fn {_, queue} -> :queue.any(fn {i, _} -> i == id end, queue) end)
  end

  # Batches go up from here; `nil` sorts after every number.
  defp rescan_from(state, id), do: %{state | rescan: min(state.rescan, id - 1)}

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
  # nothing left, images that found the queue full are read back. While
  # the database is busy nothing starts.
  defp next(%{running: nil, retry: nil} = state) do
    case pop(state) do
      :empty ->
        rescan(state)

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

  # The next rows that found the queue full, oldest first, into their
  # members' lanes. Those that do not fit are read again once these are
  # done. Each batch starts after rows the last one queued, so a row that
  # cannot be updated is not tried again and again.
  defp rescan(%{rescan: nil} = state), do: state

  defp rescan(state) do
    limit = Thumbnails.max_queue()

    case safely(fn -> Thumbnails.unqueued(state.rescan, limit, state.serving) end) do
      :busy ->
        retry_later(state)

      [_ | _] = rows ->
        {state, left} =
          Enum.reduce(rows, {state, nil}, fn {id, member_id}, {state, left} ->
            lane = {:member, member_id}

            if room?(state, lane),
              do: {push(state, id, lane, nil), left},
              else: {state, left || id}
          end)

        {last, _} = List.last(rows)

        after_id =
          cond do
            left -> left - 1
            length(rows) == limit -> last
            true -> nil
          end

        state = %{state | rescan: after_id}
        # None fitted (a lane of no length): try again next time.
        if state.waiting > 0, do: next(state), else: state

      _ ->
        %{state | rescan: nil}
    end
  end

  defp finish(%{running: job} = state, step) do
    Process.cancel_timer(job.timer)
    %{state | running: nil} |> settle(step, job.from) |> next()
  end

  # Saves an outcome on its row, then sends its message out again, after
  # whatever is still waiting for that; `from`, if any, is then answered.
  defp settle(state, step, from),
    do: settle(%{state | unsettled: state.unsettled ++ [{step, from}]})

  defp settle(%{retry: nil, unsettled: [{{_, id, _} = step, from} | rest]} = state) do
    case safely(fn -> take(step) end) do
      :busy ->
        retry_later(state)

      {:then, step} ->
        settle(%{state | unsettled: [{step, from} | rest], delay: nil})

      outcome ->
        # This image is done with: a worker that replaces this one must not
        # announce it again, whatever else still waits.
        if :counters.get(in_flight(), 1) == id, do: :counters.put(in_flight(), 1, 0)
        if from, do: GenServer.reply(from, outcome)
        recent = Enum.take([id | state.recent], Thumbnails.max_queue())
        settle(%{state | unsettled: rest, delay: nil, recent: recent})
    end
  end

  defp settle(state), do: state

  # One step of an outcome: the next one, or what to answer. A step may run
  # again after a busy database, so saving and announcing are apart: a row
  # already saved is only announced. A row with no thumbnail says why,
  # except when it is gone. One another VM settled first, before the render
  # or during it, is announced too: no page here can hear that VM.
  defp take({:save, id, {:ok, thumbnail}}) do
    case Thumbnails.record(id, thumbnail) do
      :made -> {:then, {:announce, id, :made}}
      {:none, :gone} -> {:then, {:announce, id, {:none, :gone}}}
      {:error, reason} -> {:then, {:save, id, {:error, reason}}}
    end
  end

  defp take({:save, _id, {:error, :gone}}), do: {:none, :gone}

  defp take({:save, id, {:error, reason}}) do
    if reason not in [:already_made, :settled], do: Thumbnails.mark_none(id, reason)
    {:then, {:announce, id, {:none, reason}}}
  end

  defp take({:announce, id, outcome}) do
    Thumbnails.announce(id)
    outcome
  end

  defp retry_later(%{retry: nil} = state) do
    delay = state.delay || Thumbnails.retry_ms()
    timer = Process.send_after(self(), :retry, delay)
    %{state | retry: timer, delay: min(delay * 2, Thumbnails.max_retry_ms())}
  end

  # Rows the last worker queued and never finished, and those it had no
  # room for. At a server's start they are marked interrupted; when only
  # the worker restarted, they are queued again. A command or a script
  # run beside a server leaves the server's rows alone.
  defp recover(%{recover: false} = state), do: state

  defp recover(state) do
    case safely(&serving_lock/0) do
      :busy ->
        retry_later(state)

      lock when is_pid(lock) ->
        state = %{state | serving: true}
        state = if state.looking, do: state, else: look_later(state)

        state =
          if :persistent_term.get({__MODULE__, :recovered_for}, nil) == lock,
            do: requeue(state),
            else: interrupt(state)

        if state.recover == false, do: :persistent_term.put({__MODULE__, :recovered_for}, lock)
        settle(state)

      _ ->
        %{state | recover: false}
    end
  end

  defp look_later(state) do
    Process.send_after(self(), :look_again, Thumbnails.rescan_ms())
    %{state | looking: true}
  end

  # At a server's start: every row left `pending`, up to the last one there
  # was when the worker started, since posts may come in while it waits for
  # the database. When an error stops this it is done at the next look, and
  # until then those rows are left alone: batches start after them.
  defp interrupt(%{recover: true} = state) do
    :counters.put(in_flight(), 1, 0)

    case safely(&Thumbnails.last_id/0) do
      :busy -> retry_later(state)
      id when is_integer(id) -> interrupt(%{state | recover: {:until, id}})
      _ -> state
    end
  end

  defp interrupt(%{recover: {:until, last}} = state) do
    case safely(fn -> Thumbnails.mark_interrupted(last) end) do
      :busy ->
        retry_later(state)

      ids when is_list(ids) ->
        steps = for id <- ids, do: {{:announce, id, {:none, :interrupted}}, nil}
        %{state | recover: false, rescan: 0, unsettled: steps ++ state.unsettled}

      _ ->
        state
    end
  end

  # After a restart of the worker alone: what was `pending` is read back
  # into the queue, except the image being made when the worker died, which
  # is marked interrupted for the backfill. Its message goes out again even
  # when its outcome was saved: the worker may have died before that.
  defp requeue(state) do
    died = :counters.get(in_flight(), 1)

    case safely(fn -> if died != 0, do: Thumbnails.mark_none(died, :interrupted) end) do
      :busy ->
        retry_later(state)

      _ ->
        steps = if died != 0, do: [{{:announce, died, {:none, :interrupted}}, nil}], else: []
        %{state | recover: false, rescan: 0, unsettled: steps ++ state.unsettled}
    end
  end

  # The upload being made or announced, 0 for none, where a worker that
  # replaces a dead one can read it: one counter for the VM, made by the
  # first worker.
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
      if Thumbnails.busy?(error), do: :busy, else: {:none, :gone}
  catch
    :exit, reason ->
      Logger.warning("Thumbnails: #{Exception.format_exit(reason)}")
      if Thumbnails.busy?(reason), do: :busy, else: {:none, :gone}
  end
end
