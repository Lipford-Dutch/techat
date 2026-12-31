defmodule Techat.Uploads.ThumbnailsTest do
  @moduledoc """
  Thumbnails (#102): made by the one worker after a message is saved, with
  the orientation in the pixels and no metadata; refused before libvips for
  too many pixels; a bad image leaves the message and a row saying why;
  the worker survives a crash, a timeout and a full queue; removing a
  message removes its thumbnails; the backfill and the backup carry on.
  """
  use Techat.DataCase, async: false
  use Techat.ThumbnailCase

  import Techat.ImageFixtures

  alias Techat.Chat
  alias Techat.Accounts.Scope
  alias Techat.Uploads
  alias Techat.Uploads.{FileType, Storage, Thumbnailer, Thumbnails, Upload}
  alias Techat.Uploads.Thumbnails.Vips

  setup do
    member = member_fixture(%{name: "Sam"})
    {:ok, general} = Chat.get_room(Scope.for_member(member), "general")
    %{member: member, scope: Scope.for_member(member), general: general}
  end

  defp endless_evaluation do
    {:ok, image} = Vix.Vips.Operation.gaussnoise(1_000_000, 1_000_000)
    # When the test fails, or it would keep a core busy to the end of the suite.
    on_exit(fn -> Vips.kill(image) end)
    {image, Task.async(fn -> Vix.Vips.Operation.avg(image) end)}
  end

  defp post(ctx, files) do
    files = for {content, name} <- files, do: temp_file(content, name)
    {:ok, message} = Chat.create_message(ctx.scope, ctx.general, %{"body" => ""}, files)
    message
  end

  # The message's uploads once none is pending.
  defp settled(message, ms \\ 10_000) do
    uploads = Repo.all(from(u in Upload, where: u.message_id == ^message.id, order_by: u.id))

    cond do
      Enum.all?(uploads, &(&1.thumbnail_status != "pending")) -> uploads
      ms <= 0 -> flunk("thumbnails still pending: #{inspect(uploads)}")
      true -> Process.sleep(20) && settled(message, ms - 20)
    end
  end

  # The VM's resident memory, in kB, as the system counts it.
  defp rss_kb do
    ~c"ps -o rss= -p #{System.pid()}"
    |> :os.cmd()
    |> to_string()
    |> String.trim()
    |> String.to_integer()
  end

  defp thumbnail_bytes(%Upload{} = upload), do: File.read!(Uploads.thumbnail_path(upload))

  defp eventually(fun, ms \\ 10_000) do
    cond do
      fun.() -> true
      ms <= 0 -> false
      true -> Process.sleep(20) && eventually(fun, ms - 20)
    end
  end

  # Counts each render the worker starts, by upload id.
  defp watch_renders do
    test = self()
    id = "thumbnail-renders-#{System.unique_integer()}"

    :telemetry.attach(
      id,
      [:techat, :thumbnail, :render],
      fn _event, _m, %{upload_id: upload_id}, _ -> send(test, {:render, upload_id}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)
  end

  describe "made when a message is saved" do
    test "for each of the four types, as WebP covering 480 by 300", ctx do
      message =
        post(ctx, [
          {image(:jpeg, 4000, 3000), "photo.jpg"},
          {image(:png, 1200, 600), "chart.png"},
          {image(:gif, 64, 32), "small.gif"},
          {image(:webp, 600, 1200), "tall.webp"}
        ])

      [jpeg, png, gif, webp] = settled(message)

      for upload <- [jpeg, png, gif, webp] do
        assert upload.thumbnail_status == "made"
        assert <<"RIFF", _::32, "WEBP", _::binary>> = thumbnail_bytes(upload)
      end

      assert {jpeg.thumbnail_width, jpeg.thumbnail_height} == {480, 360}
      assert {png.thumbnail_width, png.thumbnail_height} == {600, 300}
      # Never larger than the original.
      assert {gif.thumbnail_width, gif.thumbnail_height} == {64, 32}
      assert {webp.thumbnail_width, webp.thumbnail_height} == {480, 960}
      assert decode(thumbnail_bytes(png)) |> elem(2) |> close?(quarters().tl)
    end

    test "a file that is not an image gets none and no status", ctx do
      message = post(ctx, [{"just text", "notes.txt"}])
      assert [%Upload{thumbnail_status: nil, thumbnail_name: nil}] = settled(message)
    end

    test "the message goes out again with the thumbnail", ctx do
      Chat.subscribe_room(ctx.scope, ctx.general)
      message = post(ctx, [{image(:png, 100, 100), "a.png"}])
      assert_receive {:message_created, %{id: id}} when id == message.id
      assert_receive {:message_updated, %{id: ^id, uploads: [upload]}}, 5_000
      assert upload.thumbnail_status == "made"
    end
  end

  describe "orientation and metadata" do
    # The stored corner that ends up top left for each EXIF orientation.
    @top_left %{1 => :tl, 2 => :tr, 3 => :br, 4 => :bl, 5 => :tl, 6 => :bl, 7 => :br, 8 => :tr}

    for format <- [:jpeg, :webp] do
      test "orientations 1 to 8 are applied to the pixels of a #{format}", ctx do
        for orientation <- 1..8 do
          bytes = image(unquote(format), 64, 32, orientation: orientation)
          message = post(ctx, [{bytes, "o#{orientation}.img"}])
          [upload] = settled(message)

          # The row keeps the size the picture is shown at (#127).
          shown = if orientation in 5..8, do: {32, 64}, else: {64, 32}
          assert {upload.width, upload.height} == shown
          assert {upload.thumbnail_width, upload.thumbnail_height} == shown

          {w, h, corner} = decode(thumbnail_bytes(upload))
          assert {w, h} == shown

          assert close?(corner, quarters()[@top_left[orientation]]),
                 "orientation #{orientation}: top left #{inspect(corner)}"

          # The original keeps its tag, unchanged.
          original = File.read!(Uploads.path(upload))
          assert byte_size(original) == upload.size
        end
      end
    end

    test "a thumbnail carries no EXIF, GPS or XMP", ctx do
      message = post(ctx, [{image(:jpeg, 640, 480, orientation: 6), "gps.jpg"}])
      [upload] = settled(message)
      bytes = thumbnail_bytes(upload)

      # A plain VP8 WebP: no VP8X header, so no metadata chunk at all.
      assert <<"RIFF", _::32, "WEBP", "VP8", _, _::binary>> = bytes
      refute bytes =~ "VP8X"
      refute bytes =~ "EXIF"
      refute bytes =~ "Exif"
      refute bytes =~ "XMP"
      refute bytes =~ "GPS"
      refute bytes =~ "ICCP"
    end
  end

  describe "animation" do
    test "an animated GIF gets its first frame, still, and says it is animated", ctx do
      message = post(ctx, [{animated_gif(32, 16, 3), "moving.gif"}])
      [upload] = settled(message)
      assert upload.animated == true
      assert {upload.thumbnail_width, upload.thumbnail_height} == {32, 16}
      {32, 16, _} = decode(thumbnail_bytes(upload))
    end

    test "a still GIF is not animated", ctx do
      [upload] = settled(post(ctx, [{image(:gif, 32, 16), "still.gif"}]))
      assert upload.animated == false
    end
  end

  describe "limits before libvips" do
    test "a PNG claiming 50,000 by 50,000 never reaches libvips", ctx do
      watch_renders()
      message = post(ctx, [{png(50_000, 50_000), "bomb.png"}])
      [upload] = settled(message)
      assert upload.thumbnail_status == "none"
      assert upload.thumbnail_reason == "too_large"
      refute_received {:render, _}
      # The message and its original stay.
      assert File.regular?(Uploads.path(upload))
    end

    test "the budget is configurable", ctx do
      thumbnail_config(max_megapixels: 1)
      watch_renders()
      [upload] = settled(post(ctx, [{image(:png, 1001, 1000), "big.png"}]))
      assert upload.thumbnail_reason == "too_large"
      refute_received {:render, _}
    end

    test "a 16-bit interlaced PNG and a progressive CMYK JPEG that decode whole to 400 MB never reach libvips",
         ctx do
      watch_renders()
      # Each under 50 megapixels (7071 by 7071): only what decoding holds refuses them.
      files = [
        {interlaced_png16(7071, 7071), "deep.png"},
        {progressive_cmyk_jpeg(7071, 7071), "plates.jpg"}
      ]

      uploads = settled(post(ctx, files))
      assert length(uploads) == 2

      for upload <- uploads do
        assert {upload.width * upload.height, upload.thumbnail_reason} ==
                 {49_999_041, "too_large"}

        id = upload.id
        refute_received {:render, ^id}
      end
    end

    test "a 12 megapixel progressive JPEG still gets its thumbnail", ctx do
      [upload] = settled(post(ctx, [{image(:jpeg, 4000, 3000, progressive: true), "web.jpg"}]))
      assert %{sequential: false} = FileType.decoding(Uploads.path(upload))
      assert upload.thumbnail_status == "made"
    end

    # macOS's malloc may keep freed blocks for reuse (the release turns that
    # off; a test VM does not), so only Linux's figure says what was let go.
    @tag skip: match?({:unix, :darwin}, :os.type()) && "RSS keeps freed memory on macOS"
    test "the worker lets go of each image, so a progressive JPEG's memory comes back (#168)",
         ctx do
      # 16 megapixels, the largest the default decode budget lets through:
      # its decoder holds about 48 MB until the image is freed.
      jpeg = image(:jpeg, 4000, 4000, progressive: true)
      [%{thumbnail_status: "made"}] = settled(post(ctx, [{jpeg, "first.jpg"}]), 30_000)
      before = rss_kb()

      for i <- 1..6 do
        [%{thumbnail_status: "made"}] = settled(post(ctx, [{jpeg, "p#{i}.jpg"}]), 30_000)
      end

      # Freed on libvips's own thread, a moment after the worker lets go.
      assert eventually(fn -> rss_kb() - before < 30_000 end, 5_000),
             "the server grew by #{rss_kb() - before} kB over six thumbnails"
    end

    test "the decode budget holds back only what is decoded whole", ctx do
      thumbnail_config(max_decode_mb: 8)
      watch_renders()

      [streamed, whole] =
        settled(
          post(ctx, [
            {image(:jpeg, 2400, 1600), "baseline.jpg"},
            {image(:jpeg, 2400, 1600, progressive: true), "progressive.jpg"}
          ])
        )

      assert streamed.thumbnail_status == "made"
      assert whole.thumbnail_reason == "too_large"
      whole_id = whole.id
      refute_received {:render, ^whole_id}
    end

    test "what each kind costs to decode, from its header" do
      dir = test_files_dir()
      File.mkdir_p!(dir)

      cost = fn bytes, name ->
        path = Path.join(dir, name)
        File.write!(path, bytes)
        {_type, w, h} = FileType.detect(path)
        Thumbnails.decode_cost(FileType.decoding(path), w, h)
      end

      assert cost.(image(:jpeg, 4000, 3000), "a.jpg") == :streams
      assert cost.(image(:png, 4000, 3000), "a.png") == :streams
      # 4:2:0 at 4000 by 3000: 250 by 188 blocks of 16 pixels, 6 blocks each.
      assert cost.(image(:jpeg, 4000, 3000, progressive: true), "p.jpg") ==
               {:holds, 250 * 188 * 6 * 64 * 2}

      assert cost.(image(:png, 400, 300, interlaced: true), "i.png") == {:holds, 400 * 300 * 3}
      assert cost.(interlaced_png16(400, 300), "i16.png") == {:holds, 400 * 300 * 8}
      assert cost.(progressive_cmyk_jpeg(400, 296), "c.jpg") == {:holds, 50 * 37 * 4 * 64 * 2}
      assert cost.(image(:gif, 400, 300), "a.gif") == {:holds, 400 * 300 * 5}
      assert cost.(image(:webp, 400, 300), "l.webp") == {:holds, 400 * 300 * 9}
      {:ok, picture} = Vix.Vips.Image.new_from_buffer(image(:png, 400, 300))
      {:ok, lossy} = Vix.Vips.Image.write_to_buffer(picture, ".webp[Q=80]")
      assert cost.(lossy, "y.webp") == {:holds, 400 * 300 * 4}
      assert cost.("\xFF\xD8\xFF\xD9", "n.jpg") == {:holds, :infinity}
    end

    test "an image whose size is not in its header gets none", ctx do
      watch_renders()
      # A JPEG start with no frame header.
      [upload] = settled(post(ctx, [{<<0xFF, 0xD8, 0xFF, 0xD9>>, "nosize.jpg"}]))
      assert upload.thumbnail_reason == "too_large"
      refute_received {:render, _}
    end

    test "libvips's own reading of the size must agree with techat's" do
      path = Path.join(test_files_dir(), "real.png")
      File.mkdir_p!(test_files_dir())
      File.write!(path, image(:png, 400, 300))
      # Techat read 10 by 10; the file is really 400 by 300.
      assert {:error, :size_mismatch} = Vips.render(path, {10, 10}, {10, 10}, 50_000_000)
      assert {:ok, %{width: 400}} = Vips.render(path, {300, 400}, {400, 300}, 50_000_000)
      assert {:error, :too_large} = Vips.render(path, {400, 300}, {40, 30}, 1_000)
    end
  end

  describe "a bad image" do
    test "an SVG and an HTML file named .jpg reach no loader" do
      File.mkdir_p!(test_files_dir())

      for {content, name} <- [
            {~s(<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"/>), "svg.jpg"},
            {"<html><body>hi</body></html>", "page.jpg"}
          ] do
        path = Path.join(test_files_dir(), name)
        File.write!(path, content)
        assert {:error, :not_image} = Vips.render(path, {10, 10}, {10, 10}, 50_000_000)
      end
    end

    test "is stored as a file with no thumbnail, never refused", ctx do
      message =
        post(ctx, [
          {svg_with_script(), "svg.jpg"},
          {"<html></html>", "page.jpg"},
          {"", "empty.jpg"}
        ])

      for upload <- settled(message) do
        assert upload.content_type == "application/octet-stream"
        assert upload.thumbnail_status == nil
      end
    end

    test "a truncated JPEG gets a thumbnail, as a browser would show it", ctx do
      full = image(:jpeg, 1200, 900)
      half = binary_part(full, 0, div(byte_size(full), 2))
      [upload] = settled(post(ctx, [{half, "cut.jpg"}]))
      assert upload.thumbnail_status == "made"
    end

    test "a header with garbage after it gets none", ctx do
      bytes = png(64, 32) <> :crypto.strong_rand_bytes(256)
      [upload] = settled(post(ctx, [{bytes, "garbage.png"}]))
      assert upload.thumbnail_status == "none"
      assert upload.thumbnail_reason in ["not_image", "decode_error", "size_mismatch"]
      assert File.regular?(Uploads.path(upload))
    end
  end

  describe "the worker" do
    test "makes one thumbnail at a time", ctx do
      test = self()
      id = "one-at-a-time"

      # At each render, every render before it has finished.
      :telemetry.attach(
        id,
        [:techat, :thumbnail, :render],
        fn _, _, %{upload_id: upload_id}, _ ->
          earlier =
            Repo.all(
              from(u in Upload,
                where: u.id < ^upload_id and u.thumbnail_status == "pending",
                select: u.id
              )
            )

          send(test, {:render, upload_id, earlier})
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(id) end)
      files = for i <- 1..5, do: {image(:jpeg, 1600, 1200), "p#{i}.jpg"}
      message = post(ctx, files)
      settled(message)

      for _ <- 1..5 do
        assert_received {:render, _id, []}
      end
    end

    test "a full queue leaves none for now, and the worker queues it again when idle", ctx do
      thumbnail_config(max_queue: 1)
      Chat.subscribe_room(ctx.scope, ctx.general)
      :sys.suspend(Thumbnailer)
      message = post(ctx, for(i <- 1..3, do: {image(:png, 64, 32), "q#{i}.png"}))
      :sys.resume(Thumbnailer)

      # The third found the queue full, and open pages were told.
      assert_receive {:message_updated, %{id: id, uploads: [_, _, c]}}
                     when id == message.id and c.thumbnail_reason == "queue_full",
                     5_000

      # Once the other two are done, the worker takes it again by itself.
      assert eventually(fn -> Repo.get!(Upload, c.id).thumbnail_status == "made" end)
      assert Enum.all?(settled(message), &(&1.thumbnail_status == "made"))
    end

    test "a full queue that stays full leaves rows for the backfill", ctx do
      thumbnail_config(max_queue: 0)
      [c] = settled(post(ctx, [{image(:png, 64, 32), "q.png"}]))
      assert {c.thumbnail_status, c.thumbnail_reason} == {"none", "queue_full"}

      thumbnail_config(max_queue: 50)
      assert {:ok, %{made: 1, skipped: 0, failed: 0}} = Thumbnails.backfill()
      assert Repo.get!(Upload, c.id).thumbnail_status == "made"
    end

    test "one member's many photos wait in their own lane, taken in turn with others'", ctx do
      thumbnail_config(max_queue_per_member: 2)
      rae = member_fixture(%{name: "Rae"})
      rae_scope = Scope.for_member(rae)
      test = self()
      id = "lanes-#{System.unique_integer()}"

      :telemetry.attach(
        id,
        [:techat, :thumbnail, :render],
        fn _, _, %{upload_id: upload_id}, _ -> send(test, {:render, upload_id}) end,
        nil
      )

      on_exit(fn -> :telemetry.detach(id) end)

      :sys.suspend(Thumbnailer)
      sams = post(ctx, for(i <- 1..4, do: {image(:png, 64, 32), "s#{i}.png"}))

      {:ok, raes} =
        Chat.create_message(rae_scope, ctx.general, %{"body" => ""}, [
          temp_file(image(:png, 64, 32), "r.png")
        ])

      :sys.resume(Thumbnailer)

      [s1, s2, s3, s4] =
        Repo.all(from(u in Upload, where: u.message_id == ^sams.id, order_by: u.id))

      [r1] = settled(raes)
      assert eventually(fn -> Enum.all?(settled(sams), &(&1.thumbnail_status == "made")) end)

      order =
        for _ <- 1..5 do
          assert_receive {:render, upload_id}, 5_000
          upload_id
        end

      # Sam's first was running and two more waited: the fourth found Sam's
      # lane full. Rae's came next after one of Sam's, not after all of them;
      # Sam's fourth was taken again once the worker was idle.
      assert order == [s1.id, s2.id, r1.id, s3.id, s4.id]
    end

    test "a job killed mid-thumbnail leaves the message and a crashed row", ctx do
      let_go = hold_jobs()
      message = post(ctx, [{image(:png, 64, 32), "crash.png"}])
      assert_receive {:held, job, _id}
      let_go.()
      Process.exit(job, :kill)

      [upload] = settled(message)
      assert {upload.thumbnail_status, upload.thumbnail_reason} == {"none", "crashed"}
      assert {:ok, _} = Chat.get_message(ctx.scope, message.id)
      # The worker carries on.
      [next] = settled(post(ctx, [{image(:png, 64, 32), "next.png"}]))
      assert next.thumbnail_status == "made"
    end

    test "a thumbnail that takes too long is stopped", ctx do
      let_go = hold_jobs()
      thumbnail_config(timeout_ms: 1)
      [upload] = settled(post(ctx, [{image(:png, 64, 32), "slow.png"}]))
      assert {upload.thumbnail_status, upload.thumbnail_reason} == {"none", "timeout"}
      let_go.()
      thumbnail_config(timeout_ms: 30_000)
      [next] = settled(post(ctx, [{image(:png, 64, 32), "next.png"}]))
      assert next.thumbnail_status == "made"
    end

    # The time is up once the worker has the image. The test stands in for
    # libvips at that point: it computes an image that would take hours, so
    # only a stop ends it, and says when the time is up.
    test "a thumbnail that takes too long as its pixels are computed is stopped (#209)", ctx do
      let_go = hold_jobs()
      message = post(ctx, [{image(:png, 64, 32), "slow.png"}])
      assert_receive {:held, job, _id}
      let_go.()

      {image, evaluation} = endless_evaluation()
      send(Thumbnailer, {:thumbnail_evaluating, job, image})
      assert %{running: %{pid: ^job, image: %Vix.Vips.Image{}}} = :sys.get_state(Thumbnailer)
      assert Task.yield(evaluation, 100) == nil

      send(Thumbnailer, {:timeout, job})
      assert {:error, _} = Task.await(evaluation, 10_000)
      refute Process.alive?(job)
      [upload] = settled(message)
      assert {upload.thumbnail_status, upload.thumbnail_reason} == {"none", "timeout"}

      [next] = settled(post(ctx, [{image(:png, 64, 32), "next.png"}]))
      assert next.thumbnail_status == "made"
    end

    # The image a job sends is the one whose pixels it computes. A hundred
    # megapixels outlast the message by far.
    test "stopping the image a render sends ends that render (#209)" do
      path =
        Path.join(System.tmp_dir!(), "techat-large-#{System.unique_integer([:positive])}.png")

      on_exit(fn -> File.rm(path) end)
      {:ok, black} = Vix.Vips.Operation.black(10_000, 10_000)
      :ok = Vix.Vips.Image.write_to_file(black, path)

      test = self()
      size = {10_000, 10_000}
      render = fn -> Vips.render(path, size, {300, 300}, 100_000_000, test) end

      stopped = Task.async(render)
      assert_receive {:thumbnail_evaluating, _job, image}, 10_000
      :ok = Vips.kill(image)
      assert Task.await(stopped, 60_000) == {:error, :decode_error}
      # Left alone, the same file gets its thumbnail.
      assert {:ok, %{width: 300, height: 300}} = render.()
    end

    test "an exit from the database under the worker does not stop it", ctx do
      # A connection whose owner dies while the worker waits for it exits
      # the worker's call (#169), as a preload's tasks did in reannounce.
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
      test = self()

      owner =
        spawn(fn ->
          :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
          :ok = Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})

          Repo.transaction(fn ->
            send(test, :holding)
            Process.sleep(:infinity)
          end)
        end)

      assert_receive :holding
      worker = Process.whereis(Thumbnailer)
      ref = Process.monitor(worker)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          Thumbnailer.enqueue(999_999_999, ctx.member.id)
          Process.sleep(100)
          Process.exit(owner, :kill)
          # The worker answers once it is past the exit.
          :sys.get_state(Thumbnailer)
        end)

      refute_received {:DOWN, ^ref, _, _, _}
      assert Process.whereis(Thumbnailer) == worker
      assert log =~ "Thumbnails:"
    end

    test "a server's start marks what was queued interrupted; a restart of the worker alone queues it again",
         ctx do
      # What the last server left.
      :sys.suspend(Thumbnailer)
      first = post(ctx, [{image(:png, 64, 32), "a.png"}, {image(:png, 64, 32), "b.png"}])
      start_server()
      assert Enum.all?(settled(first), &(&1.thumbnail_reason == "interrupted"))

      # The same server, its worker restarted: nothing is lost.
      :sys.suspend(Thumbnailer)
      second = post(ctx, [{image(:png, 64, 32), "c.png"}, {image(:png, 64, 32), "d.png"}])
      restart_worker()
      assert Enum.all?(settled(second), &(&1.thumbnail_status == "made"))

      assert {:ok, %{made: 2}} = Thumbnails.backfill()
    end

    test "the image being made when the worker died is marked interrupted, the rest made", ctx do
      start_server()
      let_go = hold_jobs()
      message = post(ctx, [{image(:png, 64, 32), "slow.png"}, {image(:png, 64, 32), "b.png"}])

      [slow, quick] =
        Repo.all(from(u in Upload, where: u.message_id == ^message.id, order_by: u.id))

      assert_receive {:held, _job, upload_id}
      assert upload_id == slow.id
      let_go.()
      restart_worker()

      [slow, made] = settled(message)
      assert {slow.thumbnail_status, slow.thumbnail_reason} == {"none", "interrupted"}
      assert {made.id, made.thumbnail_status} == {quick.id, "made"}
    end

    test "a server's worker on a database not yet migrated starts and touches nothing (#170)" do
      assert Thumbnails.migrated?()
      # As a v1.3.0 database has it; rolled back with the test.
      Repo.query!("ALTER TABLE uploads RENAME COLUMN thumbnail_status TO thumbnail_status_old")
      refute Thumbnails.migrated?()

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          start_server()
          :sys.get_state(Thumbnailer)
        end)

      refute log =~ "Thumbnails:"
    end

    test "a worker beside a server (mix run, iex -S mix) leaves the server's rows alone", ctx do
      # Another VM holds the data folder; this one is not the server.
      {:ok, lock} = Techat.FileLock.take(Techat.ServingLock.path(Techat.Data.dir!()))

      on_exit(fn ->
        Techat.FileLock.release(lock)
        File.rm(Techat.ServingLock.path(Techat.Data.dir!()))
      end)

      :sys.suspend(Thumbnailer)
      message = post(ctx, [{image(:png, 64, 32), "a.png"}])
      restart_worker()
      # The new worker has recovered (or not) by the time it answers.
      :sys.get_state(Thumbnailer)
      [upload] = Repo.all(from(u in Upload, where: u.message_id == ^message.id))
      assert {upload.thumbnail_status, upload.thumbnail_reason} == {"pending", nil}
    end
  end

  describe "removing" do
    test "a removed message takes its thumbnails with it", ctx do
      message = post(ctx, [{image(:png, 64, 32), "a.png"}])
      [upload] = settled(message)
      thumb = Uploads.thumbnail_path(upload)
      assert File.regular?(thumb)

      {:ok, _} = Chat.delete_message(ctx.scope, message.id)
      refute File.exists?(thumb)
      refute File.exists?(Uploads.path(upload))
    end

    test "the sweep keeps a thumbnail its row names and removes one no row names", ctx do
      [upload] = settled(post(ctx, [{image(:png, 64, 32), "a.png"}]))
      {:ok, orphan} = Storage.put_binary("not anyone's")
      old = System.os_time(:second) - 7200

      for name <- [upload.thumbnail_name, orphan],
          do: File.touch!(Storage.path!(name), old)

      Uploads.sweep(3600)
      assert File.regular?(Uploads.thumbnail_path(upload))
      refute File.exists?(Storage.path!(orphan))
    end

    test "stripping old uploads leaves thumbnails and sizes alone", ctx do
      [upload] = settled(post(ctx, [{image(:jpeg, 64, 32, orientation: 6), "a.jpg"}]))
      before = thumbnail_bytes(upload)
      {:ok, _} = Uploads.strip_stored()
      after_strip = Repo.get!(Upload, upload.id)
      assert {after_strip.width, after_strip.height} == {32, 64}
      assert thumbnail_bytes(after_strip) == before
    end
  end

  describe "the backfill" do
    setup ctx do
      thumbnail_config(auto: false)
      message = post(ctx, for(i <- 1..4, do: {image(:png, 64, 32), "old#{i}.png"}))
      big = post(ctx, [{png(50_000, 50_000), "bomb.png"}, {"text", "a.txt"}])
      # Stored before thumbnails existed.
      Repo.update_all(Upload, set: [thumbnail_status: nil])
      thumbnail_config(auto: true)
      %{message: message, big: big}
    end

    test "makes what is missing, counts, and changes nothing the second time", ctx do
      assert {:ok, %{made: 4, skipped: 1, failed: 0}} = Thumbnails.backfill()
      assert Enum.all?(settled(ctx.message), &(&1.thumbnail_status == "made"))
      assert {:ok, %{made: 0, skipped: 0, failed: 0}} = Thumbnails.backfill()
    end

    test "picks up where a killed run stopped", _ctx do
      test = self()

      pid =
        spawn(fn ->
          Thumbnails.backfill(fn outcome ->
            send(test, {:one, outcome})
            Process.sleep(:infinity)
          end)
        end)

      assert_receive {:one, :made}, 5_000
      Process.exit(pid, :kill)

      assert {:ok, %{made: 3, skipped: 1, failed: 0}} = Thumbnails.backfill()
      assert {:ok, %{made: 0}} = Thumbnails.backfill()
    end

    test "a row whose file is missing is settled as missing, and not counted again", ctx do
      [first | _] =
        Repo.all(from(u in Upload, where: u.message_id == ^ctx.message.id, order_by: u.id))

      File.rm!(Uploads.path(first))

      assert {:ok, %{made: 3, skipped: 2, failed: 0}} = Thumbnails.backfill()
      gone = Repo.get!(Upload, first.id)
      assert {gone.thumbnail_status, gone.thumbnail_reason} == {"none", "missing"}
      assert {:ok, %{made: 0, skipped: 0, failed: 0}} = Thumbnails.backfill()
    end

    test "with no server running it takes rows left pending; with one, it leaves them", ctx do
      Repo.update_all(from(u in Upload, where: u.message_id == ^ctx.message.id),
        set: [thumbnail_status: "pending"]
      )

      # A server holds the data folder: its worker owns what is pending.
      {:ok, lock} = Techat.FileLock.take(Techat.ServingLock.path(Techat.Data.dir!()))
      assert {:ok, %{made: 0, skipped: 1}} = Thumbnails.backfill()

      assert Enum.all?(
               Repo.all(from(u in Upload, where: u.message_id == ^ctx.message.id)),
               &(&1.thumbnail_status == "pending")
             )

      Techat.FileLock.release(lock)
      File.rm(Techat.ServingLock.path(Techat.Data.dir!()))
      assert {:ok, %{made: 4, skipped: 0, failed: 0}} = Thumbnails.backfill()
    end

    test "an image whose size libvips reads otherwise is counted apart from a failure", ctx do
      # A GIF whose frame is far larger than its screen, as the review's
      # crafted one: refused before any decode, and not "could not be read".
      [upload] = Repo.all(from(u in Upload, where: u.message_id == ^ctx.message.id, limit: 1))
      gif = Base.decode16!("4749463839610A000A000000002C00000000FFFFFFFF0008024C01003B")
      File.write!(Uploads.path(upload), gif)

      Repo.update_all(from(u in Upload, where: u.id == ^upload.id),
        set: [content_type: "image/gif", width: 10, height: 10]
      )

      assert {:ok, %{made: 3, failed: 0, not_image: 1, too_large: 1}} = Thumbnails.backfill()
    end

    test "the release command names an image an earlier run ended with (#229)", ctx do
      [first | _] =
        Repo.all(from(u in Upload, where: u.message_id == ^ctx.message.id, order_by: u.id))

      # A name may hold what a terminal would act on.
      Repo.update_all(from(u in Upload, where: u.id == ^first.id),
        set: [original_name: "a\e[2Jb.png"]
      )

      File.write!(Path.join(Techat.Data.dir!(), "thumbnails-tried"), "#{first.id}\nnonsense\n")

      said =
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          assert {:ok, "Made 4 thumbnails." <> _} = Techat.Release.thumbnail_uploads()
        end)

      assert said ==
               "The others are done. Now \"a\\e[2Jb.png\" (upload #{first.id}) again: " <>
                 "an earlier run ended while it made this preview.\n"

      refute File.exists?(Path.join(Techat.Data.dir!(), "thumbnails-tried"))
    end

    # Each used to end every run, or could: what the file holds, or what is in
    # its place.
    for {what, make} <- [
          {"a number too large for the database", &__MODULE__.too_large/1},
          {"more ids than one query takes", &__MODULE__.too_many/1},
          {"bytes that are no text", &__MODULE__.no_text/1},
          {"what a command left that was stopped as it replaced it", &__MODULE__.left_over/1}
        ] do
      test "thumbnails-tried with #{what} stops nothing (#229)" do
        path = Path.join(Techat.Data.dir!(), "thumbnails-tried")
        unquote(make).(path)
        assert {{:ok, %{made: 4}}, ""} = backfill_said()
        for left <- [path, path <> ".new"], do: File.rm(left)
      end
    end

    def too_large(path) do
      numbers = [2 ** 63, -(2 ** 63), String.duplicate("9", 30), 0, -1]
      File.write!(path, Enum.map(numbers, &"#{&1}\n"))
    end

    def too_many(path) do
      # As many as there are uploads, or they would be left out as no ids.
      Repo.update_all(from(u in Upload, where: u.id == ^Thumbnails.last_id()), set: [id: 50_000])
      File.write!(path, Enum.map(1..40_000, &"#{&1}\n"))
    end

    def no_text(path), do: File.write!(path, <<0xFF, 0, 0xC3, "\n", 0xFE, "1\n">>)

    def left_over(path) do
      File.write!(path, "1\n")
      File.write!(path <> ".new", "1\n2")
    end

    test "the image that ended the last run is known, however many there were before it (#229)",
         ctx do
      images = from(u in Upload, where: u.message_id == ^ctx.message.id)
      last = Repo.aggregate(images, :max, :id)
      Repo.update_all(from(u in Upload, where: u.id == ^last), set: [id: 50_000])
      path = Path.join(Techat.Data.dir!(), "thumbnails-tried")
      on_exit(fn -> File.rm(path) end)
      File.write!(path, Enum.map(Enum.concat(10_001..11_000, [50_000]), &"#{&1}\n"))

      again = fn upload -> send(self(), {:again, upload.id}) end
      assert {:ok, %{made: 4}} = Thumbnails.backfill(fn _ -> :ok end, again)
      assert_received {:again, 50_000}
    end

    test "a link at the name of thumbnails-tried is replaced, not followed (#229)" do
      path = Path.join(Techat.Data.dir!(), "thumbnails-tried")
      other = Path.join(Techat.Data.dir!(), "other")
      on_exit(fn -> for left <- [path, path <> ".new", other], do: File.rm(left) end)
      File.write!(other, "as it was")
      for name <- [path, path <> ".new"], do: File.ln_s!(other, name)

      assert {{:ok, %{made: 4}}, ""} = backfill_said()
      assert File.read!(other) == "as it was"
      assert {:error, :enoent} = File.lstat(path)
      assert {:error, :enoent} = File.lstat(path <> ".new")
    end

    test "a folder at the name of thumbnails-tried is said once and stops nothing (#229)" do
      path = Path.join(Techat.Data.dir!(), "thumbnails-tried")
      on_exit(fn -> File.rm_rf!(path) end)
      File.mkdir!(path)

      assert {{:ok, %{made: 4}}, said} = backfill_said()

      assert said ==
               "#{path} is a folder, so an image that ends this command cannot be remembered. " <>
                 "Remove that folder.\n"
    end

    defp backfill_said do
      ExUnit.CaptureIO.with_io(:stderr, fn -> Thumbnails.backfill() end)
    end

    test "the release command says what it did" do
      assert {:ok, text} = Techat.Release.thumbnail_uploads()

      assert text ==
               "Made 4 thumbnails. Too large: 1. Not an image techat makes a thumbnail of: 0. " <>
                 "File missing: 0. Failed (could not be read, too slow or crashed): 0."
    end
  end
end
