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
  evaluation is killed (`Vix.Vips.Image.kill/1`), then the process. If the
  worker itself dies, its job dies with it (they are linked) and the
  supervisor starts a new one; in a server, the new one marks what was
  still queued `interrupted`, which only the backfill tries again (an image
  that brought the server down must not do it again at every start).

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

  # Rows a server's last worker queued and never finished, and those it
  # had no room for. A command run beside a server (`techatctl`) leaves
  # the server's queue alone.
  @impl true
  def handle_continue(:recover, state) do
    if serving?(), do: safely(fn -> Thumbnails.mark_interrupted() end)
    {:noreply, next(state)}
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

    {:noreply, finish(state, outcome)}
  end

  def handle_info({:EXIT, pid, reason}, %{running: %{pid: pid} = job} = state) do
    Logger.warning("A thumbnail stopped (upload #{job.id}): #{inspect(reason)}")
    {:noreply, finish(state, safely(fn -> none(job.id, :crashed) end))}
  end

  def handle_info({:timeout, pid}, %{running: %{pid: pid} = job} = state) do
    if job.image, do: Vips.kill(job.image)
    Process.unlink(pid)
    Process.exit(pid, :kill)
    Logger.warning("A thumbnail took too long and was stopped (upload #{job.id})")
    {:noreply, finish(state, safely(fn -> none(job.id, :timeout) end))}
  end

  # A job that already finished, or its timer.
  def handle_info(_message, state), do: {:noreply, state}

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
            :telemetry.execute([:techat, :thumbnail, :render], %{}, %{upload_id: id})
            worker = self()

            pid =
              spawn_link(fn ->
                send(
                  worker,
                  {:rendered, self(), Vips.render(path, shown, target, budget, worker)}
                )
              end)

            timer = Process.send_after(self(), {:timeout, pid}, Thumbnails.timeout_ms())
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

  # A server's worker, not a command's, and not in a test that leaves
  # thumbnails alone.
  defp serving?, do: Thumbnails.auto?() and not Application.get_env(:techat, :tool, false)

  # The database may refuse (a test's sandbox, a database being restored):
  # the worker keeps going.
  defp safely(fun) do
    fun.()
  rescue
    error ->
      Logger.warning("Thumbnails: #{Exception.message(error)}")
      {:none, :gone}
  end
end
