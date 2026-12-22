defmodule Techat.Uploads.Thumbnailer do
  @moduledoc """
  The one worker that makes thumbnails (`Techat.Uploads.Thumbnails`). It
  keeps a short queue (`Techat.Uploads.Thumbnails.max_queue/0`) and makes
  one thumbnail at a time, so no request or LiveView process ever decodes
  an image and libvips never holds more than one in memory.

  Each thumbnail is made in a job process linked to the worker, which is
  the only process that calls `Techat.Uploads.Thumbnails.Vips`. The worker
  traps exits, so a job that raises or is killed leaves the row saying
  `crashed` and the worker goes on with the next. A job that takes longer
  than `Techat.Uploads.Thumbnails.timeout_ms/0` is stopped: its libvips
  evaluation is killed (`Vix.Vips.Image.kill/1`), then the process. When
  the queue is full, a new image gets no thumbnail (`queue_full`), which
  the backfill retries. If the worker itself dies, its job dies with it
  (they are linked) and the supervisor starts a new one; in a server, the
  new one marks what was still queued `interrupted`.
  """
  use GenServer

  require Logger

  alias Techat.Uploads.Thumbnails
  alias Techat.Uploads.Thumbnails.Vips

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Queues a thumbnail for an upload. Returns at once."
  def enqueue(upload_id), do: GenServer.cast(__MODULE__, {:enqueue, upload_id})

  @doc """
  Makes a thumbnail for an upload through the queue and waits for it:
  `:made` or `{:none, reason}`.
  """
  def run(upload_id), do: GenServer.call(__MODULE__, {:run, upload_id}, :infinity)

  @impl true
  def init(_opts) do
    Process.flag(:trap_exit, true)
    :ok = Vips.setup()
    {:ok, %{queue: :queue.new(), running: nil}, {:continue, :recover}}
  end

  # Rows a server's last worker queued and never finished. A command run
  # beside a server (`techatctl`) leaves the server's queue alone.
  @impl true
  def handle_continue(:recover, state) do
    if Thumbnails.auto?() and not Application.get_env(:techat, :tool, false) do
      safely(fn -> Thumbnails.mark_interrupted() end)
    end

    {:noreply, state}
  end

  @impl true
  def handle_cast({:enqueue, id}, state), do: {:noreply, add(state, id, nil)}

  @impl true
  def handle_call({:run, id}, from, state), do: {:noreply, add(state, id, from)}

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

  defp add(state, id, from) do
    if :queue.len(state.queue) >= Thumbnails.max_queue() do
      outcome = safely(fn -> none(id, :queue_full) end)
      if from, do: GenServer.reply(from, outcome)
      state
    else
      next(%{state | queue: :queue.in({id, from}, state.queue)})
    end
  end

  # Starts the next job when none is running. What can be decided without
  # libvips (a file gone, too many pixels) is decided here.
  defp next(%{running: nil} = state) do
    case :queue.out(state.queue) do
      {:empty, _} ->
        state

      {{:value, {id, from}}, queue} ->
        state = %{state | queue: queue}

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

  defp finish(%{running: job} = state, outcome) do
    Process.cancel_timer(job.timer)
    if job.from, do: GenServer.reply(job.from, outcome)
    next(%{state | running: nil})
  end

  # A row with no thumbnail says why, except when it is gone or has one.
  defp none(id, reason) do
    if reason not in [:gone, :already_made], do: Thumbnails.mark_none(id, reason)
    {:none, reason}
  end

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
