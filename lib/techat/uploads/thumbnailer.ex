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
  The queue stays as short as ever. An image that finds it full meanwhile is
  kept in memory as its id alone, about 16 bytes, and marked `queue_full`
  once the database is free. That list has no cap: it grows by one id for
  each such image until then. The worker marks one for each message it sends
  itself (`:catch_up`), so it makes thumbnails and answers in between however
  long the list is.

  Any other database error (a full disk, a damaged file) may never clear, so
  it is logged and that outcome is dropped, so the queue goes on; the row
  keeps what it said. A server's worker looks for rows still waiting,
  `pending` or `queue_full`, every `Techat.Uploads.Thumbnails.rescan_ms/0`,
  and makes them, each at most once a pass, so nothing waits for a restart.

  The database may also refuse or exit from under the worker (a test's
  sandbox, a database being restored): it logs that and goes on. If the
  worker dies all the same, its job dies with it (they are linked) and the
  supervisor starts a new one.

  ## A server's start

  The rows waiting for a thumbnail are of two kinds: those the last server
  left, which are marked `interrupted` and which only the backfill tries
  again (an image that brought the server down must not do it again at every
  start), and those posted since, which are made. What keeps them apart, in
  the order it comes true:

  1. **The line is drawn before anything can be posted.** `server_starting/0`
     runs once for each start of a server, after the migrations and before
     this worker and the endpoint. It keeps the newest upload's id. Ids only
     grow and are never used again, so a row up to that id is the last
     server's and a later one is this server's, whenever anyone asks. A
     server that cannot draw the line does not start.
  2. **A worker never draws it.** It reads the line, so it does not matter
     how late it comes to its first query, what is posted meanwhile, or how
     many workers came before it. Messages about new images may be waiting
     before it has looked at anything.
  3. **`pending` rows up to the line are marked, never queued.** Until that
     has worked, every batch read from the database starts after the line.
     Then the line is dropped, for this worker and those after it, and older
     rows that had found the queue full are made too. One of those that was
     being made when the last server died is not among them: a server's
     worker sets it to `pending` before libvips sees it, so it is marked. Nor
     is one made while the database cannot save that. A backfill in another
     VM does not do this, or a server starting meanwhile would mark an image
     that is still being made.
  4. **Rows after the line are this worker's**, `pending` and `queue_full`
     alike. They are never marked for having been there at a start. A worker
     that replaces a dead one reads them back, whether or not a message about
     them was lost with it. The image that was being made is not one of them:
     it is marked `interrupted` (or announced, when its outcome was already
     saved). **An image marked `interrupted` is made again only by an
     operator's backfill, never by the running server**: no batch reads it, a
     late message about it only has it announced, and a full queue does not
     turn it into `queue_full`. Nor is it made before the marking has worked,
     in this worker or a later one.
     **A server told to stop** (`terminate/2`, for a shutdown only) sets
     every row it has still `pending` to `queue_full`, the image being made
     included, once that is let go of; the next start makes them. Those up
     to the line, those to be marked `interrupted`, and one that crashed or
     took too long are left. A server that dies, or whose database refuses
     this, leaves every row `pending`, and the next start marks them.
  5. **No other VM looks for these rows once it has seen a server.** A worker
     in a VM that is not a server (a command, `mix run`, `iex -S mix`) has no
     line and never reads a `pending` row it was not given. The backfill asks
     before each image whether a server runs, and never takes a row posted
     after it began. What it had already taken when the server started it
     makes to the end, and the server may make that one too: the first to
     finish is saved, the other is thrown away, and the server announces it
     once.
  6. **In a server, one thing at a time has a row.** While a retry waits, only its timer
     goes on: marking, saving, reading a batch and starting an image all
     wait for it, and there is never a second one. A batch is read only when
     the queue is empty and nothing is being made or saved. A pass over the
     rows goes up by id and gets to its end before the next begins, however
     often one is due. It has a row made once, even when the outcome cannot
     be saved, unless an older image finds the queue full meanwhile and sends
     it back to there.
  7. **A post is followed by its outcome.** A poster sends the message out,
     then reads its images' rows once more (`Thumbnails.queue/1`). An outcome
     saved before that read is sent out by the poster; one saved after it is
     announced under rule 9. So a page that is shown `pending` hears more,
     whether or not the worker lives to read the poster's message. Should that
     one read fail, the worker has to: it announces each image it is handed,
     whatever was done about it before.
  8. **A pass keeps away from posts under way.** It reads a `pending` row
     only if the row was there when the pass before began. A row marked
     `queue_full` was handed over already. Only a worker's first pass reads
     every `pending` row, and rule 7 covers a post under way then.
  9. **What is saved is announced, at least once.** They are two steps, and
     the worker may die between them. So an image is written down outside
     the worker before its outcome is saved, as the one being made or as one
     to be marked `interrupted`, and crossed off only after its message went
     out. The next worker announces every one still written down, with what
     its row says, whether that is a thumbnail, a reason or `interrupted`; an
     announcement that failed is written down too. A row saved as
     `queue_full` needs none of this: it is made, and announced then.

  ### What may replace what

  Every change of a row's outcome, and the earlier ones it may replace. The
  `UPDATE` itself checks this, so it holds whatever its caller knew.

  | Now | `pending` | `queue_full` | `interrupted` | made, or another reason | by the backfill: made, or another reason |
  |---|---|---|---|---|---|
  | none yet (an old row) | no | no | yes | yes | yes |
  | `pending` | no | yes, also as a server stops | yes | yes | yes |
  | `queue_full` | as a server makes it | no | yes | yes | yes |
  | `interrupted` | no | no | no | no | **yes** |
  | made, or another reason | no | no | no | no | no |

  A server's start marks `interrupted` only what is `pending`. A new row is
  `pending`, and only `queue_full` goes back to that. Whatever an update leaves alone
  is announced as it is.

  Whatever the outcome, the message is sent out again, so an open page
  swaps the placeholder for the thumbnail or for "No preview".
  """
  use GenServer

  require Logger

  alias Techat.Uploads.Thumbnails
  alias Techat.Uploads.Thumbnails.Vips

  # What outlives a worker, in a server: the last id the server before this
  # one may have left, 0 once those rows are marked; and the upload being
  # made or announced, 0 for none.
  @line 1
  @in_flight 2

  # How often a server's start asks a busy database.
  @start_tries 5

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

  @doc """
  Draws the line between what the last server left and what this one is
  sent. A one-shot child of a server's supervisor, before the worker and the
  endpoint (see "A server's start" above). A busy database is asked again a
  few times; when it still cannot say, the start stops with a sentence that
  says so.
  """
  def server_starting(tries \\ @start_tries) do
    # A contributor's database not yet migrated has nothing left in it.
    if Thumbnails.auto?() and Thumbnails.migrated?() do
      facts = :atomics.new(2, [])
      :atomics.put(facts, @line, Thumbnails.last_id())
      :persistent_term.put({__MODULE__, :closing}, [])
      :persistent_term.put({__MODULE__, :server}, facts)
    end

    :ignore
  rescue
    error ->
      busy? = Thumbnails.busy?(error)

      if busy? and tries > 1 do
        # Nothing else runs yet, and nobody waits but whoever started it.
        Process.sleep(Thumbnails.start_retry_ms())
        server_starting(tries - 1)
      else
        why = if busy?, do: "the database stayed busy", else: Exception.message(error)

        sentence =
          "techat did not start: it could not read the newest upload's id from its " <>
            "database (#{why}). It is safe to start techat again."

        Logger.error(sentence)
        {:error, sentence}
      end
  end

  @impl true
  def init(_opts) do
    Process.flag(:trap_exit, true)
    :ok = Vips.setup()

    server = :persistent_term.get({__MODULE__, :server}, nil)
    if server, do: look_later()

    state = %{
      lanes: %{},
      turns: :queue.new(),
      waiting: 0,
      running: nil,
      # What `server_starting/0` kept, `nil` when this is not a server.
      server: server,
      # How far the pass under way has come: rows after this id are still to
      # be read. `nil` when there is none.
      rescan: nil,
      # Outcomes not yet saved and announced, oldest first: `{step, from}`.
      unsettled: [],
      # Images to be marked interrupted, unless they have an outcome, and
      # announced: not made again.
      closing: closing(server),
      # Images that found the queue full while the database was busy, still
      # to be marked so.
      owed: [],
      # Whether a `:catch_up` for the next of those is on its way: only one
      # ever is.
      catching_up: false,
      # Whether a pass over the waiting rows is due; the newest upload when
      # the last pass began; and the last `pending` row this one may read.
      look: server != nil,
      seen: nil,
      known: 0,
      # The timer of the next try, while the database is busy, and how long
      # the one after that waits.
      retry: nil,
      delay: nil
    }

    {:ok, state, {:continue, :recover}}
  end

  # Kept outside the worker until each is announced, as this one may die too.
  # The image the last one was making when it died is another.
  defp closing(nil), do: []

  defp closing(server) do
    ids = :persistent_term.get({__MODULE__, :closing}, [])

    case :atomics.get(server, @in_flight) do
      0 ->
        ids

      id ->
        ids = Enum.uniq([id | ids])
        :persistent_term.put({__MODULE__, :closing}, ids)
        :atomics.put(server, @in_flight, 0)
        ids
    end
  end

  # Written down before the row changes, or before what else kept it is
  # cleared: whenever the worker dies, the next one finds it.
  defp keep(state, closing) do
    :persistent_term.put({__MODULE__, :closing}, closing)
    %{state | closing: closing}
  end

  @impl true
  def handle_continue(:recover, state), do: {:noreply, go_on(state)}

  # After a job, with nothing of it left in the worker's state: frees the
  # image the worker held, and with it the decoder's memory.
  def handle_continue(:collect, state) do
    :erlang.garbage_collect()
    {:noreply, state}
  end

  @impl true
  def handle_cast({:enqueue, id, lane}, state),
    do: {:noreply, add(state, id, lane, nil)}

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

  # The database was busy. The first to find it busy again sets the timer
  # again, and the rest wait with it.
  def handle_info(:retry, state), do: {:noreply, go_on(%{state | retry: nil})}

  def handle_info(:catch_up, state),
    do: {:noreply, %{state | catching_up: false} |> catch_up() |> next()}

  # Rows an error left without an outcome. A pass under way ends first, or
  # rows that fail each time would keep it from the rest; with a retry
  # waiting, `go_on/1` leaves everything to that.
  def handle_info(:look_again, state) do
    look_later()
    {:noreply, go_on(%{state | look: true})}
  end

  # A job that already finished (its exit, or an image it sent late), or
  # its timer.
  def handle_info(_message, state), do: {:noreply, state, {:continue, :collect}}

  # A server told to stop (rule 4). Nothing that dies comes by here, and
  # neither does a worker that failed: its reason is another.
  @impl true
  def terminate(reason, %{server: server} = state) when server != nil do
    if reason == :shutdown or match?({:shutdown, _}, reason), do: put_back(state)
  end

  def terminate(_reason, _state), do: :ok

  defp put_back(state) do
    failed =
      for {{:save, id, {:error, why}}, _} <- state.unsettled, why in [:crashed, :timeout], do: id

    stop_job(state.running)

    with :put_back <-
           safely(fn -> Thumbnails.put_back(line(state), failed ++ state.closing) end),
         do: in_flight(state, 0)
  end

  # The image being made is let go of before its row says it may be tried
  # again. A process killed inside libvips counts as gone at once, and libvips
  # ends only when told to; the job may have sent the image just now.
  defp stop_job(nil), do: :ok

  defp stop_job(%{pid: pid} = job) do
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)

    image =
      receive do
        {:thumbnail_evaluating, ^pid, image} -> image
      after
        0 -> job.image
      end

    if image, do: Vips.kill(image)
  end

  # What the last server left first, then what is to be closed, then what
  # could not be saved, then the queue.
  defp go_on(state), do: state |> mark_left() |> close() |> settle() |> catch_up() |> next()

  # The next image that found the queue full while the database was busy. One
  # the worker has by now, from a batch, gets its outcome from that.
  defp catch_up(%{retry: nil, catching_up: false, owed: [id | owed]} = state) do
    state = %{state | owed: owed}

    state =
      if has?(state, id),
        do: state,
        else: state |> rescan_from(id) |> settle({:save, id, {:error, :queue_full}}, nil)

    if state.owed != [], do: send(self(), :catch_up)
    %{state | catching_up: state.owed != []}
  end

  defp catch_up(state), do: state

  # An image the worker has, from a batch whose message came later, is not
  # queued twice: its outcome is still to be announced. One it is done with
  # is queued all the same, and only announced: its poster may have sent the
  # message out, as `pending`, after the outcome was.
  defp add(state, id, lane, from) do
    cond do
      from == nil and has?(state, id) ->
        state

      room?(state, lane) ->
        next(push(state, id, lane, from))

      # Not worth asking a busy database: only the id is kept.
      state.retry != nil ->
        if from do
          GenServer.reply(from, {:none, :queue_full})
          state
        else
          %{state | owed: [id | state.owed]}
        end

      true ->
        state |> rescan_from(id) |> settle({:save, id, {:error, :queue_full}}, from)
    end
  end

  defp has?(state, id) do
    id in state.closing or
      (state.running != nil and state.running.id == id) or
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
  # libvips (a file gone, too much to decode) is decided here, and that an
  # image is being made is on its row before the job starts. With
  # nothing left, images that found the queue full are read back. While
  # the database is busy nothing starts.
  defp next(%{running: nil, retry: nil} = state) do
    case pop(state) do
      :empty ->
        rescan(state)

      {{id, from}, popped} ->
        case safely(fn -> Thumbnails.plan(id, from != nil, state.server != nil) end) do
          # Still first in its lane at the next try.
          :busy ->
            retry_later(state)

          {:render, path, shown, target, budget} ->
            worker = self()
            # Before the job starts, or a worker killed just after leaves no
            # trace of the image it was making.
            in_flight(state, id)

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
            %{popped | running: %{id: id, pid: pid, from: from, timer: timer, image: nil}}

          {:none, reason} ->
            in_flight(state, id)
            popped |> settle({:save, id, {:error, reason}}, from) |> next()
        end
    end
  end

  defp next(state), do: state

  # The next rows that found the queue full, oldest first, into their
  # members' lanes. Those that do not fit are read again once these are
  # done. Each batch starts after rows the last one queued, so a row that
  # cannot be updated is not tried again and again.
  defp rescan(%{rescan: nil, look: false} = state), do: state

  # A pass begins. A `pending` row is read only when it was there as the
  # last one began: a newer one may belong to a post still under way, whose
  # message to the worker is to come. A worker's first pass reads all, since
  # the messages about them may have been lost with the worker before it.
  defp rescan(%{rescan: nil} = state) do
    case safely(&Thumbnails.last_id/0) do
      :busy ->
        retry_later(state)

      last when is_integer(last) ->
        rescan(%{state | look: false, rescan: 0, known: state.seen || last, seen: last})

      _ ->
        %{state | look: false}
    end
  end

  defp rescan(state) do
    limit = Thumbnails.max_queue()

    # What the last server left is not queued, marked yet or not.
    after_id = max(state.rescan, line(state))

    case safely(fn -> Thumbnails.unqueued(after_id, limit, state.known, state.closing) end) do
      :busy ->
        retry_later(state)

      [_ | _] = rows ->
        # In order, up to the first that does not fit: the next batch goes on
        # there, and no row is queued twice.
        {state, left} =
          Enum.reduce_while(rows, {state, nil}, fn {id, member_id}, {state, nil} ->
            lane = {:member, member_id}

            if room?(state, lane),
              do: {:cont, {push(state, id, lane, nil), nil}},
              else: {:halt, {state, id}}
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
        rescan(%{state | rescan: nil})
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
    case safely(fn -> take(step, from != nil) end) do
      :busy ->
        retry_later(state)

      {:then, step} ->
        settle(%{state | unsettled: [{step, from} | rest], delay: nil})

      told_or_failed ->
        {state, outcome} =
          case {told_or_failed, step} do
            {{:told, outcome}, _} -> {state, outcome}
            # Made after all, and announced then.
            {_, {:announce, _, {:none, :queue_full}}} -> {state, {:none, :queue_full}}
            # Saved, and nobody has heard: at the next look.
            {_, {:announce, _, outcome}} -> {to_close(state, id), outcome}
            {failed, _} -> {state, failed}
          end

        # This image is done with: a worker that replaces this one must not
        # announce it again, whatever else still waits.
        if state.server && :atomics.get(state.server, @in_flight) == id, do: in_flight(state, 0)
        if from, do: GenServer.reply(from, outcome)
        settle(%{state | unsettled: rest, delay: nil})
    end
  end

  defp settle(state), do: state

  # One step of an outcome: the next one, or what to answer. A step may run
  # again after a busy database, so saving and announcing are apart: a row
  # already saved is only announced. A row with no thumbnail says why,
  # except when it is gone. One another VM settled first, before the render
  # or during it, is announced too: no page here can hear that VM.
  defp take({:save, id, {:ok, thumbnail}}, again?) do
    case Thumbnails.record(id, thumbnail, again?) do
      :made -> {:then, {:announce, id, :made}}
      {:none, :gone} -> {:then, {:announce, id, {:none, :gone}}}
      {:error, reason} -> {:then, {:save, id, {:error, reason}}}
    end
  end

  defp take({:save, _id, {:error, :gone}}, _again?), do: {:told, {:none, :gone}}

  defp take({:save, id, {:error, reason}}, again?) do
    if reason not in [:already_made, :settled], do: Thumbnails.mark_none(id, reason, again?)
    {:then, {:announce, id, {:none, reason}}}
  end

  defp take({:announce, id, outcome}, _again?) do
    Thumbnails.announce(id)
    {:told, outcome}
  end

  defp to_close(%{server: nil} = state, _id), do: state
  defp to_close(state, id), do: keep(state, Enum.uniq([id | state.closing]))

  defp retry_later(%{retry: nil} = state) do
    delay = state.delay || Thumbnails.retry_ms()
    timer = Process.send_after(self(), :retry, delay)
    %{state | retry: timer, delay: min(delay * 2, Thumbnails.max_retry_ms())}
  end

  # Marks what the last server left. When an error other than a busy
  # database stops this it is done at the next look.
  defp mark_left(%{retry: nil} = state) do
    case line(state) do
      0 -> state
      last -> mark_left(state, last, safely(fn -> Thumbnails.left_pending(last) end))
    end
  end

  defp mark_left(state), do: state

  defp mark_left(state, last, ids) when is_list(ids) do
    state = keep(state, Enum.uniq(ids ++ state.closing))

    case safely(fn -> Thumbnails.mark_interrupted(last) end) do
      :marked ->
        :atomics.put(state.server, @line, 0)
        # Older rows that had found the queue full are made after all.
        %{state | look: true}

      :busy ->
        retry_later(state)

      _ ->
        state
    end
  end

  defp mark_left(state, _last, :busy), do: retry_later(state)
  defp mark_left(state, _last, _error), do: state

  # Marks each and announces it; one that has an outcome is only announced.
  # When an error other than a busy database stops this it is done at the
  # next look, and until then nothing makes the image.
  defp close(%{retry: nil, closing: [_ | _]} = state) do
    Enum.reduce_while(state.closing, state, fn id, state ->
      closed =
        safely(fn ->
          Thumbnails.mark_none(id, :interrupted, false)
          Thumbnails.announce(id)
          :closed
        end)

      case closed do
        :closed -> {:cont, keep(state, List.delete(state.closing, id))}
        :busy -> {:halt, retry_later(state)}
        _ -> {:cont, state}
      end
    end)
  end

  defp close(state), do: state

  defp line(%{server: nil}), do: 0
  defp line(%{server: server}), do: :atomics.get(server, @line)

  # Where a worker that replaces a dead one can read it.
  defp in_flight(%{server: nil}, _id), do: :ok
  defp in_flight(%{server: server}, id), do: :atomics.put(server, @in_flight, id)

  defp look_later, do: Process.send_after(self(), :look_again, Thumbnails.rescan_ms())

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
