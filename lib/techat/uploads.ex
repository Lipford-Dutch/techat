defmodule Techat.Uploads do
  @moduledoc """
  Files people attach to messages, and members' photos. Every rule about
  them lives here: the limits, what a file is (decided from its bytes), who
  may fetch it, and keeping files on disk in step with their rows.

  A file reaches this module as `%{path: path, name: name}`: a file on disk
  that the caller owns (a finished LiveView upload) and the name the browser
  gave it. Messages with files are posted through `Techat.Chat`, which calls
  the attachment functions here inside its own transaction.

  Files are written before their rows and removed after them: a row never
  points at a missing file, and when a write fails the file is removed. A
  file left by a crash between the two is removed by `sweep/1`.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}
  alias Techat.Chat.{Access, Message}

  alias Techat.Uploads.{
    ByteLimiter,
    FileName,
    FileType,
    Metadata,
    Photos,
    Storage,
    Thumbnails,
    Upload,
    UploadLimiter
  }

  @max_files 10

  ## Limits

  @doc "The most files one message carries."
  def max_files, do: @max_files

  @doc "The largest attachment, in MB (`TECHAT_MAX_UPLOAD_MB`, 25 by default)."
  def max_upload_mb, do: config(:max_upload_mb, 25)

  @doc "The largest attachment, in bytes."
  def max_upload_bytes, do: max_upload_mb() * 1_000_000

  @doc "The largest photo, in MB (`TECHAT_MAX_PHOTO_MB`, 5 by default)."
  def max_photo_mb, do: config(:max_photo_mb, 5)

  @doc "The largest photo, in bytes."
  def max_photo_bytes, do: max_photo_mb() * 1_000_000

  defp config(key, default) do
    :techat |> Application.get_env(__MODULE__, []) |> Keyword.get(key, default)
  end

  ## Attachments

  @doc """
  Checks files for a message before any of their bytes are read: at most
  #{@max_files}, each a readable file within the size limit as the disk
  has it. Returns `{:ok, files}` with each file's `:size` added, or
  `{:error, :too_many_files | :upload_too_large | :upload_unreadable}`.
  """
  def check_attachments(files) when is_list(files) do
    if length(files) > @max_files,
      do: {:error, :too_many_files},
      else: stat_all(files, max_upload_bytes(), :upload_too_large)
  end

  def check_attachments(_files), do: {:error, :upload_unreadable}

  @doc """
  Counts files against the member's limits: files in 10 minutes
  (`UploadLimiter`) and bytes in an hour (`ByteLimiter`), less any bytes a
  file says were counted when its upload started (`:reserved`). Nothing is
  counted when either refuses: `{:error, :uploads_too_fast}` or
  `{:error, :upload_bytes_exceeded}`.
  """
  def count_against_limits(_scope, []), do: :ok

  def count_against_limits(%Scope{member: %Member{id: id}}, files) do
    bytes = files |> Enum.map(&max(&1.size - Map.get(&1, :reserved, 0), 0)) |> Enum.sum()

    with :ok <- UploadLimiter.hit(id, length(files)) do
      case ByteLimiter.reserve(id, bytes) do
        :ok ->
          :ok

        error ->
          UploadLimiter.unhit(id, length(files))
          error
      end
    end
  end

  @doc "Takes back what `count_against_limits/2` counted, for a send refused after it."
  def refund_limits(_scope, []), do: :ok

  def refund_limits(%Scope{member: %Member{id: id}}, files) do
    UploadLimiter.unhit(id, length(files))
    bytes = files |> Enum.map(&max(&1.size - Map.get(&1, :reserved, 0), 0)) |> Enum.sum()
    ByteLimiter.release(id, bytes)
  end

  @doc """
  Reads what each checked file is (`Techat.Uploads.FileType`, its first
  64 KB, and a WebP's chunk headers) and cleans its name. Run after the limits, once per send.
  An HEIC or HEIF photo is refused, `{:error, :heic}`: its location could
  not be removed, and most browsers cannot show it.
  """
  def describe_all(files) do
    described =
      Enum.map(files, fn file ->
        {type, width, height} = FileType.detect(file.path)

        Map.merge(file, %{
          original_name: FileName.clean(file.name),
          content_type: type,
          width: width,
          height: height
        })
      end)

    if Enum.any?(described, &(&1.content_type == "image/heic")),
      do: {:error, :heic},
      else: {:ok, described}
  end

  @doc """
  True when the browser says a file chosen for upload is an HEIC or HEIF
  photo, by its type or its name, so it is refused before any of it is sent.
  """
  def heic_name_or_type?(name, type) do
    type = if is_binary(type), do: String.downcase(type), else: ""
    name = if is_binary(name), do: String.downcase(name), else: ""

    type in ["image/heic", "image/heif", "image/heic-sequence", "image/heif-sequence"] or
      String.ends_with?(name, [".heic", ".heif"])
  end

  @doc """
  Stores described files, runs `fun` with them (maps ready to become rows),
  and returns what `fun` returns. When `fun` returns an error or raises, the
  stored files are removed again.
  """
  def with_stored(files, fun) do
    with {:ok, stored} <- store_all(files) do
      try do
        case fun.(stored) do
          {:ok, _} = ok ->
            ok

          other ->
            Storage.delete(Enum.map(stored, & &1.stored_name))
            other
        end
      rescue
        error ->
          Storage.delete(Enum.map(stored, & &1.stored_name))
          reraise error, __STACKTRACE__
      end
    end
  end

  defp store_all(files) do
    Enum.reduce_while(files, {:ok, []}, fn file, {:ok, acc} ->
      case store_one(file) do
        {:ok, stored_file} ->
          {:cont, {:ok, [stored_file | acc]}}

        {:error, _} ->
          Storage.delete(Enum.map(acc, & &1.stored_name))
          {:halt, {:error, :upload_unreadable}}
      end
    end)
    |> case do
      {:ok, stored} -> {:ok, Enum.reverse(stored)}
      error -> error
    end
  end

  defp store_one(file) do
    case Metadata.strip_file(file.path, file.content_type) do
      {:stripped, iodata} ->
        with {:ok, name} <- Storage.put_binary(iodata) do
          {:ok, %{file | size: IO.iodata_length(iodata)} |> Map.put(:stored_name, name)}
        end

      unchanged when unchanged in [:unchanged, :too_large] ->
        with {:ok, name} <- Storage.put(file.path) do
          {:ok, Map.put(file, :stored_name, name)}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc false
  # Inserts attachment rows for a message, inside the caller's transaction.
  def insert_attachments!(%Message{} = message, uploader_id, stored) do
    now = DateTime.utc_now(:second)

    rows =
      for file <- stored do
        file
        |> row(uploader_id, "attachment", now)
        |> Map.put(:message_id, message.id)
      end

    Repo.insert_all(Upload, rows)
    :ok
  end

  @doc false
  # Deletes a message's attachment rows inside the caller's transaction and
  # returns their stored names and their thumbnails', for `remove_files/1`
  # once it commits.
  def delete_attachment_rows!(message_id) do
    {_, names} =
      Repo.delete_all(
        from(u in Upload,
          where: u.message_id == ^message_id,
          select: [u.stored_name, u.thumbnail_name]
        )
      )

    names |> List.flatten() |> Enum.reject(&is_nil/1)
  end

  @doc "Removes stored files from disk; call it after the database change commits."
  def remove_files(stored_names), do: Storage.delete(stored_names)

  ## Serving

  @doc """
  An attachment the member may fetch: one on a message that is not removed,
  in a room they may read. Anything else, including an id that is not a
  number, is `{:error, :not_found}`.
  """
  def get_attachment(scope, id) do
    with {:ok, id} <- Techat.Accounts.parse_id(id),
         %Upload{} = upload <- fetch_attachment(id) || {:error, :not_found},
         true <- is_nil(upload.message.deleted_at) || {:error, :not_found},
         :ok <- Access.check_read(scope, upload.message.room) do
      {:ok, upload}
    else
      _ -> {:error, :not_found}
    end
  end

  defp fetch_attachment(id) do
    Repo.one(
      from(u in Upload,
        where: u.id == ^id and u.kind == "attachment" and not is_nil(u.message_id),
        preload: [message: :room]
      )
    )
  end

  @doc """
  A member's current photo, for any active member; for a guest, only the
  photo of someone who shares a room or a direct message with them (or
  their own), so a guest sees no face from outside their rooms. An old
  photo, an attachment or a missing id is `{:error, :not_found}`.
  """
  def get_photo(scope, id) do
    with true <- Access.active?(scope) || {:error, :not_found},
         {:ok, id} <- Techat.Accounts.parse_id(id),
         %Upload{} = upload <-
           Repo.one(
             from(u in Upload,
               as: :upload,
               where: u.id == ^id and u.kind == "photo",
               where: exists(photo_owners(scope))
             )
           ) || {:error, :not_found} do
      {:ok, upload}
    else
      _ -> {:error, :not_found}
    end
  end

  # Whose photo the upload is, as far as `scope` may see it.
  defp photo_owners(scope) do
    owners = from(m in Member, as: :owner, where: m.photo_id == parent_as(:upload).id)

    if Access.guest?(scope) do
      me = scope.member.id

      shared =
        from(theirs in Techat.Chat.Membership,
          join: mine in Techat.Chat.Membership,
          on: mine.room_id == theirs.room_id and mine.member_id == ^me,
          where: theirs.member_id == parent_as(:owner).id
        )

      where(owners, [m], m.id == ^me or exists(shared))
    else
      owners
    end
  end

  @doc """
  Strips metadata from the JPEG, PNG and WebP files stored before
  stripping existed (or before it covered WebP), in place: each file is
  rewritten through a temporary file and renamed over the old one, and its
  row's size updated. A file over `Techat.Uploads.Metadata.max_strip_bytes/0`
  is left as it is. Safe beside a running server, and safe to run again.
  Returns `{:ok, %{changed: n, too_large: n}}`.

  Each image's row also gets the width and height it is shown at
  (`Techat.Uploads.FileType`): a photo stored before techat read its EXIF
  orientation, turned a quarter (orientation 5 to 8), had its width and
  height the wrong way round.
  """
  def strip_stored do
    uploads =
      Repo.all(
        from(u in Upload,
          where: u.content_type in ^Metadata.stripped_types(),
          select: %{
            id: u.id,
            stored_name: u.stored_name,
            content_type: u.content_type,
            width: u.width,
            height: u.height
          },
          order_by: [asc: u.id]
        )
      )

    counts =
      Enum.reduce(uploads, %{changed: 0, too_large: 0}, fn upload, counts ->
        outcome = strip_one_stored(upload)
        displayed_size(upload)

        case outcome do
          :changed -> Map.update!(counts, :changed, &(&1 + 1))
          :too_large -> Map.update!(counts, :too_large, &(&1 + 1))
          _ -> counts
        end
      end)

    {:ok, counts}
  end

  defp strip_one_stored(%{stored_name: name} = upload) do
    with true <- Storage.valid_name?(name),
         path = Storage.path!(name),
         {:stripped, iodata} <- Metadata.strip_file(path, upload.content_type) do
      tmp = path <> "-" <> Base.encode16(:crypto.strong_rand_bytes(4), case: :lower) <> ".tmp"

      with :ok <- File.write(tmp, iodata),
           :ok <- File.rename(tmp, path) do
        Repo.update_all(from(u in Upload, where: u.id == ^upload.id),
          set: [size: IO.iodata_length(iodata)]
        )

        :changed
      else
        _ ->
          File.rm(tmp)
          :failed
      end
    end
  end

  # The row says the size the image is shown at, as a new upload's does.
  defp displayed_size(%{stored_name: name} = upload) do
    with true <- Storage.valid_name?(name),
         {_type, w, h} when is_integer(w) and is_integer(h) <-
           FileType.detect(Storage.path!(name)),
         true <- {w, h} != {upload.width, upload.height} do
      Repo.update_all(from(u in Upload, where: u.id == ^upload.id), set: [width: w, height: h])
    end
  end

  @doc "The path of an upload's file on disk."
  def path(%Upload{stored_name: name}), do: Storage.path!(name)

  @doc "The path of an upload's thumbnail on disk, or nil when it has none."
  def thumbnail_path(%Upload{} = upload) do
    if Upload.thumbnail?(upload), do: Storage.path!(upload.thumbnail_name)
  end

  @doc "True when the upload is served inline as an image; everything else is a download."
  defdelegate image?(upload), to: Upload

  ## Photos

  defdelegate set_photo(scope, member_id, file), to: Photos
  defdelegate remove_photo(scope, member_id), to: Photos

  ## Housekeeping

  @doc """
  Removes what a failure left behind, older than `age_seconds`: temporary
  files from a copy that never finished, files with no row (a thumbnail
  counts as its upload's), attachment rows
  whose message is gone, photos no member uses, and anything in the
  pending folder (an upload whose request died before it cleaned up).
  """
  def sweep(age_seconds \\ 3600) do
    cutoff = System.os_time(:second) - age_seconds
    cutoff_at = DateTime.from_unix!(cutoff)

    {_, stale} =
      Repo.delete_all(
        from(u in Upload,
          as: :upload,
          where: u.inserted_at < ^cutoff_at,
          where:
            (u.kind == "attachment" and is_nil(u.message_id)) or
              (u.kind == "photo" and
                 not exists(from(m in Member, where: m.photo_id == parent_as(:upload).id))),
          select: [u.stored_name, u.thumbnail_name]
        )
      )

    Storage.delete(stale |> List.flatten() |> Enum.reject(&is_nil/1))

    for entry <- Storage.list_older_than(cutoff) do
      case entry do
        {:stored, name} ->
          unless Repo.exists?(
                   from(u in Upload, where: u.stored_name == ^name or u.thumbnail_name == ^name)
                 ),
                 do: Storage.delete([name])

        {:other, path} ->
          File.rm(path)
      end
    end

    Enum.each(Storage.list_pending_older_than(cutoff), &File.rm_rf/1)

    :ok
  end

  ## Shared with Photos

  @doc false
  # Each file's size from the disk, refused past `max_bytes` with `too_large`.
  def stat_all(files, max_bytes, too_large) do
    Enum.reduce_while(files, {:ok, []}, fn file, {:ok, acc} ->
      case stat_file(file, max_bytes) do
        {:ok, file} -> {:cont, {:ok, [file | acc]}}
        {:error, :too_large} -> {:halt, {:error, too_large}}
        {:error, _} -> {:halt, {:error, :upload_unreadable}}
      end
    end)
    |> case do
      {:ok, files} -> {:ok, Enum.reverse(files)}
      error -> error
    end
  end

  defp stat_file(%{path: path} = file, max_bytes) when is_binary(path) do
    case File.stat(path) do
      {:ok, %{type: :regular, size: size}} when size > max_bytes -> {:error, :too_large}
      {:ok, %{type: :regular, size: size}} -> {:ok, Map.put(file, :size, size)}
      _ -> {:error, :unreadable}
    end
  end

  defp stat_file(_file, _max_bytes), do: {:error, :unreadable}

  @doc false
  def row(file, uploader_id, kind, now) do
    file
    |> Map.take([:stored_name, :original_name, :content_type, :size, :width, :height])
    |> Map.merge(%{uploader_id: uploader_id, kind: kind, inserted_at: now, updated_at: now})
    |> Map.put(
      :thumbnail_status,
      if(kind == "attachment", do: Thumbnails.initial_status(file.content_type))
    )
  end
end
