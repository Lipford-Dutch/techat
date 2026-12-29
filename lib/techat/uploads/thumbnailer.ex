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

  The database may refuse or exit from under the worker (a test's sandbox,
  a database being restored): it logs that and goes on. If the worker dies
  all the same, its job dies with it (they are linked) and the supervisor
  starts a new one, which takes what was still `pending` back into its
  queue, except the image it was making when it died, marked
  `interrupted`. Only a server's start marks every image still `pending`
  `interrupted`, which only the backfill tries again: an image that brought
  the server down must not do it again at every start. A worker in any
  other VM (a command, `mix run`, `iex -S mix` beside a running server)
  makes the thumbnails it is given and leaves the server's rows alone.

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
      overflowed: serving?()
    }

    {:ok, state, {:continue, :recover}}
  end

  # Rows the last worker queued and never finished, and those it had no
  # room for. At a server's start they are marked interrupted; when only
  # the worker restarted, they are queued again. A command or a script
  # run beside a server leaves the server's rows alone.
  @impl true
  def handle_continue(:recover, state) do
    state =
      case serving_lock() do
        nil ->
          state

        lock ->
          state =
            if :persistent_term.get({__MODULE__, :recovered_for}, nil) == lock do
              requeue(state)
            else
              safely(fn -> Thumbnails.mark_interrupted() end)
              :persistent_term.put({__MODULE__, :recovered_for}, lock)
              state
            end

          :counters.put(in_flight(), 1, 0)
          state
      end

    {:noreply, next(state)}
  end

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
    outcome =
      safely(fn ->
        case result do
          {:ok, thumbnail} ->
            with :made <- Thumbnails.record(job.id, thumbnail) do
              Thumbnails.announce(job.id)
              :made
            end

          {:error, reason} ->
            none(job.id, reason)
        end
      end)

    {:noreply, finish(state, outcome), {:continue, :collect}}
  end

  def handle_info({:EXIT, pid, reason}, %{running: %{pid: pid} = job} = state) do
    Logger.warning("A thumbnail stopped (upload #{job.id}): #{inspect(reason)}")
    {:noreply, finish(state, safely(fn -> none(job.id, :crashed) end)), {:continue, :collect}}
  end

  def handle_info({:timeout, pid}, %{running: %{pid: pid} = job} = state) do
    if job.image, do: Vips.kill(job.image)
    Process.unlink(pid)
    Process.exit(pid, :kill)
    Logger.warning("A thumbnail took too long and was stopped (upload #{job.id})")
    {:noreply, finish(state, safely(fn -> none(job.id, :timeout) end)), {:continue, :collect}}
  end

  # A job that already finished (its exit, or an image it sent late), or
  # its timer.
  def handle_info(_message, state), do: {:noreply, state, {:continue, :collect}}

  defp add(state, id, lane, from) do
    if room?(state, lane) do
      next(push(state, id, lane, from))
    else
      outcome = safely(fn -> none(id, :queue_full) end)
      if from, do: GenServer.reply(from, outcome)
      %{state | overflowed: true}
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
  # nothing left, images that found the queue full are queued again.
  defp next(%{running: nil} = state) do
    case pop(state) do
      :empty ->
        retry_overflowed(state)

      {{id, from}, state} ->
        case safely(fn -> Thumbnails.plan(id) end) do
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
            %{state | running: %{id: id, pid: pid, from: from, timer: timer, image: nil}}

          {:none, reason} ->
            outcome = safely(fn -> none(id, reason) end)
            if from, do: GenServer.reply(from, outcome)
            next(state)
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

      _ ->
        %{state | overflowed: false}
    end
  end

  defp retry_overflowed(state), do: state

  defp finish(%{running: job} = state, outcome) do
    Process.cancel_timer(job.timer)
    :counters.put(in_flight(), 1, 0)
    if job.from, do: GenServer.reply(job.from, outcome)
    next(%{state | running: nil})
  end

  # A row with no thumbnail says why, except when it is gone or has one,
  # and its message goes out again so open pages say "No preview".
  defp none(id, reason) do
    if reason not in [:gone, :already_made] do
      Thumbnails.mark_none(id, reason)
      Thumbnails.announce(id)
    end

    {:none, reason}
  end

  # After a restart of the worker alone: what was `pending` goes back into
  # the queue, oldest first, except the image being made when the worker
  # died, which is marked interrupted for the backfill.
  defp requeue(state) do
    case :counters.get(in_flight(), 1) do
      0 -> :ok
      id -> safely(fn -> none(id, :interrupted) end)
    end

    case safely(fn -> Thumbnails.pending() end) do
      rows when is_list(rows) ->
        Enum.reduce(rows, state, fn {id, member_id}, state ->
          lane = {:member, member_id}

          if room?(state, lane) do
            push(state, id, lane, nil)
          else
            safely(fn -> none(id, :queue_full) end)
            %{state | overflowed: true}
          end
        end)

      _ ->
        state
    end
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
  defp serving?, do: serving_lock() != nil

  defp serving_lock do
    with false <- Application.get_env(:techat, :tool, false),
         true <- Thumbnails.auto?(),
         lock when is_pid(lock) <- Process.whereis(Techat.ServingLock),
         true <- safely(&Thumbnails.migrated?/0) do
      lock
    else
      _ -> nil
    end
  end

  # The database may refuse or exit (a test's sandbox, a database being
  # restored, a connection whose owner died under a preload): the worker
  # keeps going.
  defp safely(fun) do
    fun.()
  rescue
    error ->
      Logger.warning("Thumbnails: #{Exception.message(error)}")
      {:none, :gone}
  catch
    :exit, reason ->
      Logger.warning("Thumbnails: #{Exception.format_exit(reason)}")
      {:none, :gone}
  end
end
