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
    megapixels by default), or a size techat cannot read from the header,
    checked before libvips sees the file;
  - `not_image`, `size_mismatch`, `decode_error`: libvips refused it, or
    its reading of the size disagreed with techat's;
  - `timeout`, `crashed`: the work took too long and was stopped, or its
    process died;
  - `queue_full`, `interrupted`: the queue was full, or the server stopped
    with it queued.

  `backfill/1` (`techatctl uploads thumbnails`) makes thumbnails for files
  stored before thumbnails existed and tries again those that were
  `queue_full` or `interrupted`.
  """

  import Ecto.Query, warn: false

  alias Techat.Repo
  alias Techat.Uploads.{FileType, Storage, Thumbnailer, Upload}

  # The preview box, 240 by 150 CSS pixels, on a 2x screen.
  @box {480, 300}
  # A very long or tall image is cut by the box anyway: no side past this.
  @max_side 1_920

  @retry_reasons ~w(queue_full interrupted)

  @doc "The most pixels an image may have and get a thumbnail (`TECHAT_THUMBNAIL_MAX_MEGAPIXELS`)."
  def budget_pixels, do: config(:max_megapixels, 50) * 1_000_000

  @doc "How long one thumbnail may take, in milliseconds."
  def timeout_ms, do: config(:timeout_ms, 30_000)

  @doc "How many thumbnails may wait for the worker."
  def max_queue, do: config(:max_queue, 50)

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
  message just saved). Returns at once.
  """
  def queue(uploads) do
    if auto?() do
      for %Upload{thumbnail_status: "pending", id: id} <- List.wrap(uploads),
          do: Thumbnailer.enqueue(id)
    end

    :ok
  end

  @doc """
  Makes thumbnails for every image attachment that has none yet: those
  stored before thumbnails existed, and those left `queue_full` or
  `interrupted`. One at a time, through the same worker, so it is safe
  beside a running server; each file is recorded as it is done, so a
  stopped run picks up where it left off. Returns
  `{:ok, %{made: n, skipped: n, failed: n}}`; `on_each` is called with
  each outcome.
  """
  def backfill(on_each \\ fn _ -> :ok end) do
    Stream.unfold(0, fn after_id ->
      case next_unmade(after_id) do
        nil -> nil
        id -> {id, id}
      end
    end)
    |> Enum.reduce(%{made: 0, skipped: 0, failed: 0}, fn id, counts ->
      outcome = Thumbnailer.run(id)
      on_each.(outcome)
      Map.update!(counts, bucket(outcome), &(&1 + 1))
    end)
    |> then(&{:ok, &1})
  end

  defp bucket(:made), do: :made

  defp bucket({:none, reason}) when reason in [:too_large, :not_image, :gone, :already_made],
    do: :skipped

  defp bucket(_), do: :failed

  # The next image attachment after `after_id` with no thumbnail tried yet.
  defp next_unmade(after_id) do
    Repo.one(
      from(u in Upload,
        where: u.id > ^after_id and u.kind == "attachment" and not is_nil(u.message_id),
        where: u.content_type in ^FileType.image_types(),
        where:
          is_nil(u.thumbnail_status) or
            (u.thumbnail_status == "none" and u.thumbnail_reason in ^@retry_reasons),
        order_by: [asc: u.id],
        limit: 1,
        select: u.id
      )
    )
  end

  @doc false
  # Marks rows as having no thumbnail, `reason` saying why, unless one was
  # made meanwhile.
  def mark_none(ids, reason) do
    Repo.update_all(
      from(u in Upload,
        where: u.id in ^List.wrap(ids),
        where: is_nil(u.thumbnail_status) or u.thumbnail_status != "made"
      ),
      set: [thumbnail_status: "none", thumbnail_reason: Atom.to_string(reason)]
    )

    :ok
  end

  @doc false
  # Rows a server's worker queued but never finished: the server stopped
  # with them queued. They are retried by the backfill.
  def mark_interrupted do
    Repo.update_all(
      from(u in Upload, where: u.thumbnail_status == "pending"),
      set: [thumbnail_status: "none", thumbnail_reason: "interrupted"]
    )

    :ok
  end

  @doc false
  # What the worker needs to make one thumbnail, decided before libvips
  # sees anything: `{:render, path, size_shown, target, budget}` or
  # `{:none, reason}`. The size is read again from the file's own header.
  def plan(upload_id) do
    with %Upload{} = upload <- Repo.get(Upload, upload_id) || {:none, :gone},
         true <- upload.thumbnail_status != "made" || {:none, :already_made},
         true <- Storage.valid_name?(upload.stored_name) || {:none, :gone},
         path = Storage.path!(upload.stored_name),
         true <- File.regular?(path) || {:none, :gone},
         {type, w, h} <- FileType.detect(path),
         true <- type in FileType.image_types() || {:none, :not_image},
         true <- (is_integer(w) and is_integer(h)) || {:none, :too_large},
         true <- w * h <= budget_pixels() || {:none, :too_large} do
      {:render, path, {w, h}, target_size(w, h), budget_pixels()}
    end
  end

  @doc false
  # Stores a rendered thumbnail and records it on the row, unless the row
  # is gone or already has one (a backfill beside the server's worker);
  # then the file is removed again.
  def record(upload_id, %{data: data, width: w, height: h, animated: animated}) do
    with {:ok, name} <- Storage.put_binary(data) do
      {count, _} =
        Repo.update_all(
          from(u in Upload,
            where: u.id == ^upload_id,
            where: is_nil(u.thumbnail_status) or u.thumbnail_status != "made"
          ),
          set: [
            thumbnail_name: name,
            thumbnail_width: w,
            thumbnail_height: h,
            thumbnail_status: "made",
            thumbnail_reason: nil,
            animated: animated
          ]
        )

      if count == 1 do
        :made
      else
        Storage.delete([name])
        {:none, :gone}
      end
    else
      {:error, _} -> {:none, :decode_error}
    end
  end

  @doc false
  # Sends the message out again so open pages show the thumbnail.
  def announce(upload_id) do
    case Repo.one(from(u in Upload, where: u.id == ^upload_id, select: u.message_id)) do
      nil -> :ok
      message_id -> Techat.Chat.Messages.reannounce(message_id)
    end
  end
end
