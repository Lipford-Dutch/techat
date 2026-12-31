defmodule Techat.Uploads.Thumbnails do
  @moduledoc """
  Thumbnails of image attachments (JPEG, PNG, GIF and WebP), shown in the
  room and thread in place of the original, which loads only in the image
  dialog and on Download.

  ## When and where

  An image attachment's row is stored with `thumbnail_status` `"pending"`
  and, once its message is saved, queued with `Techat.Uploads.Thumbnailer`,
  whichever door it came through (the page, the API or MCP). The message
  is shown at once with a placeholder of the preview's fixed size; the
  thumbnail is written into the uploads folder under a random name of its
  own (`Techat.Uploads.Storage`), the row records it as `"made"`, and the
  message is sent out again so open pages swap it in.

  A thumbnail is a WebP with no metadata, the EXIF orientation applied to
  its pixels, sized to cover the preview box (240 by 150 CSS pixels) on a
  2x screen, 480 by 300, and never larger than the original. An animated
  GIF or WebP gets its first frame, still; the dialog plays the original.

  ## When there is none

  A bad image never fails an upload: the message keeps its original and the
  row says `"none"` with a reason (`thumbnail_reason`):

  - `too_large`: more than the pixel budget (`budget_pixels/0`, 50
    megapixels by default), more memory to decode than the decode budget
    (`budget_decode_bytes/0`, for a kind decoded whole: `decode_cost/3`),
    or a size techat cannot read from the header, all checked before
    libvips sees the file;
  - `not_image`, `size_mismatch`, `decode_error`: libvips refused it, or
    its reading of the size disagreed with techat's;
  - `timeout`, `crashed`: the work took too long and was stopped, or its
    process died;
  - `queue_full`, `interrupted`: the queue was full (the worker tries again
    when it has nothing to do, and a server told to stop leaves what it had
    waiting so), or the server died with it queued (or the worker died while
    making it);
  - `missing`: the row is there but its file is not on disk.

  Each of these is announced like a thumbnail made, so an open page shows
  "No preview" in place of the placeholder.

  `backfill/1` (`techatctl uploads thumbnails`) makes thumbnails for files
  stored before thumbnails existed and tries again those that were
  `queue_full` or `interrupted`; with no server running, it also takes
  those still `pending`.
  """

  import Ecto.Query, warn: false

  require Logger

  alias Techat.Repo
  alias Techat.Uploads.{FileType, Storage, Thumbnailer, Upload}

  # The preview box, 240 by 150 CSS pixels, on a 2x screen.
  @box {480, 300}
  # A very long or tall image is cut by the box anyway: no side past this.
  @max_side 1_920

  @retry_reasons ~w(queue_full interrupted)

  @doc "The most pixels an image may have and get a thumbnail (`TECHAT_THUMBNAIL_MAX_MEGAPIXELS`)."
  def budget_pixels, do: config(:max_megapixels, 50) * 1_000_000

  @doc """
  The most memory decoding one image may hold at once, in bytes
  (`TECHAT_THUMBNAIL_MAX_DECODE_MB`, 48 by default), for the kinds that
  are decoded whole (`decode_cost/3`).
  """
  def budget_decode_bytes, do: config(:max_decode_mb, 48) * 1_048_576

  @doc "How long one thumbnail may take, in milliseconds."
  def timeout_ms, do: config(:timeout_ms, 30_000)

  @doc "How long the worker waits before it first asks a busy database again, in milliseconds."
  def retry_ms, do: config(:retry_ms, 5_000)

  @doc "The longest it waits between two tries, in milliseconds."
  def max_retry_ms, do: config(:max_retry_ms, 60_000)

  @doc "How long a server's start waits before it asks a busy database again, in milliseconds."
  def start_retry_ms, do: config(:start_retry_ms, 1_000)

  @doc "How often a server's worker looks for images left without an outcome, in milliseconds."
  def rescan_ms, do: config(:rescan_ms, 300_000)

  @doc "How many thumbnails may wait for the worker."
  def max_queue, do: config(:max_queue, 50)

  @doc "How many of one member's thumbnails may wait for the worker: two messages' worth."
  def max_queue_per_member, do: config(:max_queue_per_member, 20)

  @doc false
  # False in tests that do not exercise thumbnails, so posting an image
  # queues nothing (rows stay "pending").
  def auto?, do: config(:auto, true)

  defp config(key, default) do
    :techat |> Application.get_env(__MODULE__, []) |> Keyword.get(key, default)
  end

  @doc """
  The size a thumbnail of an image shown at `width` by `height` is made at:
  just covering the 480 by 300 box, never larger than the image, no side
  over #{@max_side}.
  """
  def target_size(width, height) when width > 0 and height > 0 do
    {bw, bh} = @box
    scale = max(bw / width, bh / height)
    scale = Enum.min([scale, 1.0, @max_side / width, @max_side / height])
    {max(1, round(width * scale)), max(1, round(height * scale))}
  end

  @doc "The status a new attachment row starts with: pending for an image, nil otherwise."
  def initial_status(content_type) do
    if content_type in FileType.image_types(), do: "pending"
  end

  @doc """
  Queues a thumbnail for each pending image among `uploads` (rows of a
  message just saved and sent out). Returns at once.

  The worker may have found a row by itself before the message went out, and
  announced it to pages that did not know the message yet. So the rows are
  read once more: when one has an outcome by now, the message is sent out
  again here. An outcome saved after this read is announced after it.
  """
  def queue(uploads) do
    if auto?() do
      waiting = for %Upload{thumbnail_status: "pending"} = u <- List.wrap(uploads), do: u
      settled = tell_settled(waiting)
      for u <- waiting, u.id not in settled, do: Thumbnailer.enqueue(u.id, u.uploader_id)
    end

    :ok
  end

  defp tell_settled([]), do: []

  # The message is posted whatever happens here: when the database refuses,
  # every image goes to the worker, which announces it.
  defp tell_settled([%Upload{message_id: message_id} | _] = waiting) do
    ids = Enum.map(waiting, & &1.id)

    settled =
      Repo.all(
        from(u in Upload, where: u.id in ^ids and u.thumbnail_status != "pending", select: u.id)
      )

    if settled != [], do: Techat.Chat.Messages.reannounce(message_id)
    settled
  rescue
    error ->
      Logger.warning("Thumbnails: #{Exception.message(error)}")
      []
  catch
    :exit, reason ->
      Logger.warning("Thumbnails: #{Exception.format_exit(reason)}")
      []
  end

  @doc """
  Makes thumbnails for every image attachment that has none yet: those
  stored before thumbnails existed, and those left `queue_full` or
  `interrupted`; and, when no server holds the data folder
  (`Techat.ServingLock`), those left `pending` by one that stopped. While
  a server runs, `pending` and `queue_full` rows are its own worker's, which
  makes them by itself: no image is made twice, and its open pages hear of
  each. A server may start meanwhile, so this is asked again before each
  image, and an image posted since the backfill began is never taken. One
  at a time, through the same worker, so it is safe beside a running
  server; each file is recorded as it is done, so a stopped run picks up
  where it left off. Returns
  `{:ok, %{made: n, skipped: n, failed: n, too_large: n, not_image: n,
  missing: n}}`: `skipped` is the three after it together (and rows gone
  or made meanwhile); `on_each` is called with each outcome.

  An image may crash the decoder, and the whole VM with it (#229). So a file in
  the data folder, `thumbnails-tried`, names the one being made, and one that is
  still there at the start of a run is left for its end. `retrying` is called
  with its row just before it is tried again: that may be the last there is to
  say.
  """
  def backfill(on_each \\ fn _ -> :ok end, retrying \\ fn _ -> :ok end) do
    last = last_id()
    tried = tried()

    counts = %{made: 0, skipped: 0, failed: 0, too_large: 0, not_image: 0, missing: 0}

    {counts, server?} =
      {0, false}
      |> Stream.unfold(fn {after_id, server?} ->
        server? = server? or server?()

        with id when id != nil <- next_unmade(after_id, last, tried, server?),
             do: {{id, server?}, {id, server?}}
      end)
      |> Enum.reduce({counts, false}, fn {id, server?}, {counts, _} ->
        {make(id, tried, counts, on_each), server?}
      end)

    # The one tried longest ago first, so that each gets its turn when another
    # ends every run.
    {counts, _} =
      Enum.reduce(tried, {counts, {tried, server?}}, fn id, {counts, {tried, server?}} ->
        server? = server? or server?()
        others = List.delete(tried, id)

        if next_unmade(id - 1, min(id, last), [], server?) do
          retrying.(Repo.get(Upload, id))
          {make(id, others, counts, on_each), {others, server?}}
        else
          note_tried(others)
          {counts, {others, server?}}
        end
      end)

    {:ok, counts}
  end

  # One seen running keeps its rows, even if it stops again.
  defp server?, do: Techat.ServingLock.held?(Techat.Data.dir!())

  # Makes one, with its id last in the file while that lasts.
  defp make(id, others, counts, on_each) do
    note_tried(others ++ [id])
    outcome = Thumbnailer.run(id)
    note_tried(others)
    on_each.(outcome)
    Enum.reduce(buckets(outcome), counts, &Map.update!(&2, &1, fn n -> n + 1 end))
  end

  defp tried_path, do: Path.join(Techat.Data.dir!(), "thumbnails-tried")

  # Whatever is in the file, it must not stop the command: only ids there can
  # be, and few enough for one query. 1,000 images that each ended a run are far
  # more than there will be, and one left out is only tried in its usual place.
  defp tried do
    path = tried_path()

    with {:ok, %{type: :regular}} <- File.lstat(path),
         {:ok, {:ok, text}} <- File.open(path, [:read, :raw, :binary], &:file.read(&1, 65_536)) do
      last = last_id()

      for(
        line <- String.split(text, "\n"),
        {id, ""} <- [Integer.parse(line)],
        id in 1..last//1,
        uniq: true,
        do: id
      )
      |> Enum.take(1_000)
    else
      {:ok, %{type: :directory}} ->
        IO.puts(
          :stderr,
          "#{path} is a folder, so an image that ends this command cannot be remembered. " <>
            "Remove that folder."
        )

        []

      _ ->
        []
    end
  end

  # The file is replaced whole, so a stopped command cannot leave half of one.
  # One that cannot be written (a full disk) is no reason to stop.
  defp note_tried([]), do: File.rm(tried_path())

  defp note_tried(ids) do
    new = tried_path() <> ".new"
    # What a command stopped at this point left.
    File.rm(new)

    with :ok <- File.write(new, Enum.map(ids, &"#{&1}\n"), [:exclusive]),
         :ok <- File.rename(new, tried_path()),
         do: :ok,
         else: (_ -> File.rm(new))
  end

  # A file libvips reads as another size than its header says is not the
  # image it claims to be: not one techat makes a thumbnail of, and never
  # tried again, so it is not counted as a failure.
  defp buckets(:made), do: [:made]
  defp buckets({:none, :too_large}), do: [:skipped, :too_large]

  defp buckets({:none, reason}) when reason in [:not_image, :size_mismatch],
    do: [:skipped, :not_image]

  defp buckets({:none, :missing}), do: [:skipped, :missing]
  defp buckets({:none, reason}) when reason in [:gone, :already_made, :settled], do: [:skipped]
  defp buckets(_), do: [:failed]

  @doc """
  What a backfill did, in one line for `techatctl uploads thumbnails`: how
  many it made, and of the rest how many were too large, not an image
  techat makes a thumbnail of, missing their file, or failed.
  """
  def summary(%{made: made} = counts) do
    "Made #{made} #{if made == 1, do: "thumbnail", else: "thumbnails"}. " <>
      "Too large: #{counts.too_large}. Not an image techat makes a thumbnail of: #{counts.not_image}. " <>
      "File missing: #{counts.missing}. Failed (could not be read, too slow or crashed): #{counts.failed}."
  end

  # The next image attachment after `after_id`, up to `last` and none of
  # `except`, with no thumbnail tried yet (and, with no `server?` running, one a
  # server left queued).
  defp next_unmade(after_id, last, except, server?) do
    statuses = if server?, do: [], else: ["pending"]
    reasons = if server?, do: @retry_reasons -- ["queue_full"], else: @retry_reasons

    Repo.one(
      from(u in attachments(),
        where: u.id > ^after_id and u.id <= ^last and u.id not in ^except,
        where:
          is_nil(u.thumbnail_status) or u.thumbnail_status in ^statuses or
            (u.thumbnail_status == "none" and u.thumbnail_reason in ^reasons),
        order_by: [asc: u.id],
        limit: 1,
        select: u.id
      )
    )
  end

  defp attachments do
    from(u in Upload,
      where: u.kind == "attachment" and not is_nil(u.message_id),
      where: u.content_type in ^FileType.image_types()
    )
  end

  @doc false
  # At most `limit` rows after `after_id` that found the queue full, oldest
  # first, with the member who posted each: `[{upload_id, member_id}]`; and
  # those still `pending` up to the id `known`, for a server's worker. None
  # of `except`.
  def unqueued(after_id, limit, known, except) do
    Repo.all(
      from(u in attachments(),
        where: u.id > ^after_id and u.id not in ^except,
        where:
          (u.thumbnail_status == "pending" and u.id <= ^known) or
            (u.thumbnail_status == "none" and u.thumbnail_reason == "queue_full"),
        order_by: [asc: u.id],
        limit: ^limit,
        select: {u.id, u.uploader_id}
      )
    )
  end

  @doc false
  # True once the database has the thumbnail columns. A contributor's
  # database not yet migrated (dev does not migrate at start) has none, and
  # a server's start must leave it alone so the server starts
  # and Phoenix's page can say to run the migrations.
  def migrated? do
    Repo.query!("SELECT 1 FROM pragma_table_info('uploads') WHERE name = 'thumbnail_status'").rows !=
      []
  end

  # Rows whose outcome may still change: none yet, or `queue_full`; and
  # `interrupted` when the backfill is asking (`again?`). Each update says
  # itself what it may replace, whatever its caller knew: see the table in
  # `Techat.Uploads.Thumbnailer`.
  defp unsettled(query, again?) do
    reasons = if again?, do: @retry_reasons, else: ["queue_full"]

    from(u in query,
      where:
        is_nil(u.thumbnail_status) or u.thumbnail_status == "pending" or
          (u.thumbnail_status == "none" and u.thumbnail_reason in ^reasons)
    )
  end

  @doc false
  # Marks a row as having no thumbnail, `reason` saying why, unless it was
  # settled meanwhile. A full queue is news only about one still `pending`.
  def mark_none(id, reason, again?) do
    row = from(u in Upload, where: u.id == ^id)

    row =
      if reason == :queue_full,
        do: where(row, [u], u.thumbnail_status == "pending"),
        else: unsettled(row, again?)

    Repo.update_all(row,
      set: [thumbnail_status: "none", thumbnail_reason: Atom.to_string(reason)]
    )

    :ok
  end

  @doc false
  # The newest upload's id, 0 when there is none.
  def last_id, do: Repo.one(from(u in Upload, select: max(u.id))) || 0

  @doc false
  # One row still `pending`, up to `last`, for each message: those to send
  # out again once `mark_interrupted/1` has run. A page may have stayed open.
  def left_pending(last) do
    Repo.all(
      from(u in Upload,
        where: u.thumbnail_status == "pending" and u.id <= ^last and not is_nil(u.message_id),
        group_by: u.message_id,
        select: min(u.id)
      )
    )
  end

  @doc false
  # Rows up to `last` a server's worker queued but never finished, at the
  # server's next start: the server died with them queued. They are
  # retried by the backfill.
  def mark_interrupted(last) do
    Repo.update_all(
      from(u in Upload, where: u.thumbnail_status == "pending" and u.id <= ^last),
      set: [thumbnail_status: "none", thumbnail_reason: "interrupted"]
    )

    :marked
  end

  @doc false
  # Rows after `after_id` still `pending` as a server stops, except those of
  # `except`: the next one makes them, as it does those that found the queue
  # full.
  def put_back(after_id, except) do
    Repo.update_all(
      from(u in Upload,
        where: u.thumbnail_status == "pending" and u.id > ^after_id and u.id not in ^except
      ),
      set: [thumbnail_status: "none", thumbnail_reason: "queue_full"]
    )

    :put_back
  end

  @doc false
  # What the worker needs to make one thumbnail, decided before libvips
  # sees anything: `{:render, path, size_shown, target, budget}` or
  # `{:none, reason}`. The size and the decoding facts are read again from
  # the file's own header. One marked `interrupted` is made only when the
  # backfill asks (`again?`): it may have brought a worker or a server down.
  # For a server's worker (`server?`), one to be rendered says so on its row
  # by the time this returns (`mark_being_made/1`). A command does not say
  # so: a server that starts meanwhile would take the image for its own last
  # run's, and set it aside while the command makes it.
  def plan(upload_id, again?, server?) do
    with %Upload{} = upload <- Repo.get(Upload, upload_id) || {:none, :gone},
         true <- upload.thumbnail_status != "made" || {:none, :already_made},
         true <- unsettled?(upload, again?) || {:none, :settled},
         true <- Storage.valid_name?(upload.stored_name) || {:none, :missing},
         path = Storage.path!(upload.stored_name),
         true <- File.regular?(path) || {:none, :missing},
         {type, w, h} <- FileType.detect(path),
         true <- type in FileType.image_types() || {:none, :not_image},
         true <- (is_integer(w) and is_integer(h)) || {:none, :too_large},
         true <- w * h <= budget_pixels() || {:none, :too_large},
         true <- fits_decode?(FileType.decoding(path), w, h) || {:none, :too_large} do
      if server? and upload.thumbnail_reason == "queue_full", do: mark_being_made(upload_id)
      {:render, path, {w, h}, target_size(w, h), budget_pixels()}
    end
  end

  @doc false
  # An image that found the queue full is `pending` again while it is made,
  # as any other is. Should it bring the server down, the next start marks it
  # `interrupted`, rather than make it again.
  def mark_being_made(id) do
    Repo.update_all(
      from(u in Upload,
        where: u.id == ^id and u.thumbnail_status == "none",
        where: u.thumbnail_reason == "queue_full"
      ),
      set: [thumbnail_status: "pending", thumbnail_reason: nil]
    )

    :ok
  end

  defp unsettled?(%Upload{thumbnail_status: "none", thumbnail_reason: reason}, again?),
    do: reason == "queue_full" or (again? and reason in @retry_reasons)

  defp unsettled?(_upload, _again?), do: true

  defp fits_decode?(facts, w, h) do
    case decode_cost(facts, w, h) do
      :streams -> true
      {:holds, bytes} -> is_integer(bytes) and bytes <= budget_decode_bytes()
    end
  end

  @doc """
  What decoding an image costs in memory, from the facts of its header
  (`Techat.Uploads.FileType.decoding/1`) and the size it is shown at:
  `:streams` when the decoder reads it a strip at a time (a baseline JPEG,
  a PNG that is not interlaced), so the pixel budget bounds it; otherwise
  `{:holds, bytes}`, what the decoder holds for the whole image at once,
  which must fit `budget_decode_bytes/0`. Unknown facts hold everything.

  The bytes per pixel were measured as the growth of the VM's memory while
  libvips made the thumbnail (decision 159 in docs/PLAN.md); at the
  default budget, 48 MB, a file of each kind just under it grew the VM by
  51 to 66 MB:

  - a progressive JPEG keeps every DCT coefficient, two bytes each, per
    component at its sampling, padded to whole blocks (3 bytes a pixel for
    4:2:0, 6 for 4:4:4, 8 for CMYK);
  - an interlaced PNG keeps the decoded image, channels times bytes per
    sample;
  - a GIF keeps the decoded frame and its indexes, 5 bytes a pixel;
  - a lossy WebP without alpha keeps an RGBA frame, 4; lossless, with
    alpha or animated, 9.
  """
  def decode_cost(%{format: :jpeg, sequential: true}, _w, _h), do: :streams
  def decode_cost(%{format: :png, interlaced: false}, _w, _h), do: :streams

  def decode_cost(%{format: :jpeg, width: w, height: h, components: components}, _w, _h) do
    h_max = components |> Enum.map(&elem(&1, 0)) |> Enum.max()
    v_max = components |> Enum.map(&elem(&1, 1)) |> Enum.max()
    mcu_columns = ceil_div(w, 8 * h_max)
    mcu_rows = ceil_div(h, 8 * v_max)

    blocks =
      components
      |> Enum.map(fn {hs, vs} -> mcu_columns * hs * (mcu_rows * vs) end)
      |> Enum.sum()

    {:holds, blocks * 64 * 2}
  end

  def decode_cost(%{format: :png, channels: channels, sample_bytes: bytes}, w, h),
    do: {:holds, w * h * channels * bytes}

  def decode_cost(%{format: :gif}, w, h), do: {:holds, w * h * 5}
  def decode_cost(%{format: :webp, coding: :lossy}, w, h), do: {:holds, w * h * 4}
  def decode_cost(%{format: :webp}, w, h), do: {:holds, w * h * 9}
  def decode_cost(_facts, _w, _h), do: {:holds, :infinity}

  defp ceil_div(a, b), do: div(a + b - 1, b)

  @doc false
  # Stores a rendered thumbnail and records it on the row, unless the row
  # is gone or already has one (a backfill beside the server's worker);
  # then the file is removed again. So it is when the database is busy: the
  # caller still has the bytes, and a file no row names would be swept
  # (`Techat.Uploads.sweep/1`) if the wait were long.
  def record(upload_id, %{data: data} = thumbnail, again?) do
    case Storage.put_binary(data) do
      {:ok, name} ->
        count =
          try do
            record_file(upload_id, name, thumbnail, again?)
          rescue
            error ->
              if busy?(error), do: Storage.delete([name])
              reraise error, __STACKTRACE__
          end

        if count == 1 do
          :made
        else
          Storage.delete([name])
          {:none, :gone}
        end

      {:error, _} ->
        {:error, :decode_error}
    end
  end

  defp record_file(upload_id, name, %{width: w, height: h, animated: animated}, again?) do
    {count, _} =
      Repo.update_all(
        unsettled(from(u in Upload, where: u.id == ^upload_id), again?),
        set: [
          thumbnail_name: name,
          thumbnail_width: w,
          thumbnail_height: h,
          thumbnail_status: "made",
          thumbnail_reason: nil,
          animated: animated
        ]
      )

    count
  end

  @doc false
  # True for an error that only asks to be tried again, and changed nothing:
  # SQLite's write lock was not free in time, or no connection of the pool
  # was in time (each may be waiting for that lock). A preload's task that
  # met either exits with the error inside its reason.
  def busy?(%Exqlite.Error{message: message}),
    do: message in ["Database busy", "Database is busy", "database is locked"]

  def busy?(%DBConnection.ConnectionError{reason: :queue_timeout}), do: true

  # The pool gives this one, met when the wait outlasts the query's own
  # timeout, no reason of its own.
  def busy?(%DBConnection.ConnectionError{message: message}),
    do: message == "connection not available because deadline reached while in queue"

  def busy?({reason, _where}), do: busy?(reason)
  def busy?(_reason), do: false

  @doc false
  # Sends the message out again so open pages show the thumbnail.
  def announce(upload_id) do
    case Repo.one(from(u in Upload, where: u.id == ^upload_id, select: u.message_id)) do
      nil -> :ok
      message_id -> Techat.Chat.Messages.reannounce(message_id)
    end
  end
end
