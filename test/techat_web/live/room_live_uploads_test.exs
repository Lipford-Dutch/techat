defmodule TechatWeb.RoomLiveUploadsTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Techat.{Chat, Repo}
  alias Techat.Accounts.Scope
  alias Techat.Chat.Message
  alias Techat.Uploads.{Storage, Upload}

  setup %{conn: conn} do
    _owner = owner_fixture()
    sam = member_fixture(%{"name" => "Sam Taylor"})
    rae = member_fixture(%{"name" => "Rae Lee"})

    %{
      sam: sam,
      rae: rae,
      sam_conn: sign_in_member(conn, sam),
      rae_conn: sign_in_member(Phoenix.ConnTest.build_conn(), rae)
    }
  end

  defp choose(view, files) do
    file_input(
      view,
      "#attach-form",
      :files,
      for({name, content} <- files, do: %{name: name, content: content, type: mime(name)})
    )
  end

  defp mime(name), do: MIME.from_path(name)

  defp send_message(view, body) do
    view |> form("#composer", message: %{body: body}) |> render_submit()
  end

  test "an HEIC photo is refused as it is chosen, with one sentence", %{sam_conn: sam_conn} do
    {:ok, view, _} = live(sam_conn, ~p"/rooms/general")

    input =
      file_input(view, "#attach-form", :files, [
        %{name: "IMG_0001.HEIC", content: heic(), type: "image/heic"}
      ])

    render_upload(input, "IMG_0001.HEIC")
    assert render(view) =~ "iPhone photos in HEIC are not taken yet. Send it as a JPEG."
  end

  test "attach, send, the other client sees the preview, and the download is the same bytes",
       %{sam_conn: sam_conn, rae_conn: rae_conn} do
    {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/general")
    {:ok, rae_view, _} = live(rae_conn, ~p"/rooms/general")

    input = choose(sam_view, [{"shot.png", png(640, 480)}, {"notes.txt", "plain notes"}])
    assert render_upload(input, "shot.png") =~ "shot.png"
    render_upload(input, "notes.txt")
    assert has_element?(sam_view, "#chosen-files li", "notes.txt")

    send_message(sam_view, "Have a look")

    [message] = Repo.all(Message) |> Repo.preload(:uploads)
    image = Enum.find(message.uploads, &(&1.original_name == "shot.png"))
    notes = Enum.find(message.uploads, &(&1.original_name == "notes.txt"))
    refute has_element?(sam_view, "#chosen-files")

    # The other client: the preview box waits for its thumbnail (#102;
    # tests make none unless they ask), the original only in the dialog,
    # loaded when it opens, with its size known ahead; and a download row
    # with the name and size.
    assert has_element?(
             rae_view,
             ~s(#room-upload-open-#{image.id}[data-preview="pending"][aria-busy="true"])
           )

    refute has_element?(rae_view, ~s(#message-#{message.id} img[src="/uploads/#{image.id}"]))

    assert has_element?(
             rae_view,
             ~s|#room-upload-dialog-#{image.id} img[data-src="/uploads/#{image.id}"][alt="shot.png"][width="640"][height="480"]:not([src])|
           )

    # `.upload--image`: a fixed 240 by 150 box, so the list never jumps.
    assert has_element?(rae_view, "#room-upload-open-#{image.id}.w-60.h-\\[150px\\]")

    assert has_element?(
             rae_view,
             ~s(dialog#room-upload-dialog-#{image.id}[aria-label="shot.png"])
           )

    assert has_element?(
             rae_view,
             ~s(#message-#{message.id} a[href="/uploads/#{notes.id}"][download]),
             "notes.txt"
           )

    assert has_element?(rae_view, "#message-#{message.id}", "11 bytes")

    assert response(get(rae_conn, ~p"/uploads/#{image.id}"), 200) == png(640, 480)
    assert response(get(rae_conn, ~p"/uploads/#{notes.id}"), 200) == "plain notes"
  end

  test "a message can be files only", %{sam_conn: conn} do
    {:ok, view, _} = live(conn, ~p"/rooms/general")
    input = choose(view, [{"a.txt", "a"}])
    render_upload(input, "a.txt")
    send_message(view, "")

    assert [%Message{body: ""}] = Repo.all(Message)
    assert Repo.aggregate(Upload, :count) == 1
  end

  test "an oversize file is refused with the configured limit, and the rest is kept",
       %{sam_conn: conn} do
    put_upload_config(max_upload_mb: 1)
    {:ok, view, _} = live(conn, ~p"/rooms/general")

    input = choose(view, [{"ok.txt", "fine"}, {"big.bin", :binary.copy("x", 1_000_001)}])
    render_upload(input, "ok.txt")
    html = render(view)
    assert html =~ "Upload is over 1 MB. Try a smaller file."
    assert has_element?(view, "#chosen-files li.border-error", "big.bin")

    html = send_message(view, "Keep this text")
    assert html =~ "Upload is over 1 MB. Try a smaller file."
    assert has_element?(view, "#composer-body", "Keep this text")
    assert Repo.all(Message) == []

    # Removing the refused file lets the rest go.
    [big] = Enum.filter(view |> upload_entries(), &(&1.client_name == "big.bin"))
    view |> element(~s(button[phx-value-ref="#{big.ref}"])) |> render_click()
    send_message(view, "Keep this text")
    assert [%Message{body: "Keep this text"}] = Repo.all(Message)
    assert Repo.aggregate(Upload, :count) == 1
  end

  test "the limit is checked again when the message is saved", %{sam_conn: conn} do
    # The page took its limit when it opened; a file it let through is still
    # measured on disk when the message is saved, so passing the page's own
    # check is not enough.
    {:ok, view, _} = live(conn, ~p"/rooms/general")
    input = choose(view, [{"big.bin", :binary.copy("x", 1_000_001)}])
    render_upload(input, "big.bin")
    put_upload_config(max_upload_mb: 1)

    html = send_message(view, "with the big file")
    assert html =~ "Upload is over 1 MB. Try a smaller file."
    assert has_element?(view, "#composer-body", "with the big file")
    assert Repo.all(Message) == []
    assert stored_files() == []
  end

  test "an eleventh file is refused, and sending says why", %{sam_conn: conn} do
    {:ok, view, _} = live(conn, ~p"/rooms/general")
    files = for n <- 1..11, do: {"f#{n}.txt", "#{n}"}
    input = choose(view, files)
    render_upload(input, "f1.txt")

    html = render(view)
    assert html =~ "A message can carry up to 10 files. Remove some and try again."

    html = send_message(view, "eleven")
    assert html =~ "A message can carry up to 10 files. Remove some and try again."
    assert Repo.all(Message) == []
  end

  test "a file waits in the data folder, and an abandoned composer leaves nothing behind",
       %{sam_conn: conn} do
    {:ok, view, _} = live(conn, ~p"/rooms/general")
    # Earlier tests' pending files may still be going away, so look only
    # at the file this test adds.
    before = File.ls!(Storage.pending_dir())
    input = choose(view, [{"draft.png", png()}])
    render_upload(input, "draft.png")

    # While it waits to be sent the file is in the data folder's tmp/, not
    # the system temp folder.
    assert [pending] = File.ls!(Storage.pending_dir()) -- before
    pending = Path.join(Storage.pending_dir(), pending)
    assert File.read!(pending) == png()

    # The upload's process is watched by the one that removes the file;
    # wait for both to end once the page closes.
    [%{ref: ref}] = upload_entries(view)
    [entry_pid] = upload_pids(view, ref)
    {:monitored_by, watchers} = Process.info(entry_pid, :monitored_by)
    refs = for pid <- [entry_pid | watchers], pid != self(), do: Process.monitor(pid)
    GenServer.stop(view.pid, :normal)
    for ref <- refs, do: assert_receive({:DOWN, ^ref, _, _, _}, 5_000)

    refute File.exists?(pending)
    assert stored_files() == []
    assert Repo.aggregate(Upload, :count) == 0
  end

  test "past the bytes per hour a file is refused when its upload starts",
       %{sam_conn: conn} do
    put_upload_config(max_upload_mb_per_hour: 1)
    {:ok, view, _} = live(conn, ~p"/rooms/general")
    input = choose(view, [{"a.bin", :binary.copy("x", 600_000)}])
    render_upload(input, "a.bin")
    send_message(view, "first")

    input = choose(view, [{"b.bin", :binary.copy("x", 600_000)}])
    render_upload(input, "b.bin")

    refusal =
      "Uploads are limited to 1 MB an hour, and this file would pass it. Wait a while and try again."

    assert render(view) =~ refusal
    html = send_message(view, "second")
    assert html =~ refusal
    assert has_element?(view, "#composer-body", "second")
    assert Repo.aggregate(Message, :count) == 1
  end

  describe "bytes counted for a file that made no message are given back" do
    # Under 1 MB an hour, a 600 KB file fits only once the first 600 KB are
    # given back.
    setup do
      put_upload_config(max_upload_mb_per_hour: 1)
      :ok
    end

    defp heic_as_jpeg, do: heic() <> :binary.copy("x", 600_000)

    defp next_file_fits(view) do
      input = choose(view, [{"next.bin", :binary.copy("x", 600_000)}])
      render_upload(input, "next.bin")
      count = Repo.aggregate(Message, :count)
      send_message(view, "next")
      assert Repo.aggregate(Message, :count) == count + 1
    end

    test "when the send is refused", %{sam_conn: conn} do
      {:ok, view, _} = live(conn, ~p"/rooms/general")
      input = choose(view, [{"photo.jpg", heic_as_jpeg()}])
      render_upload(input, "photo.jpg")

      assert send_message(view, "refused") =~
               "iPhone photos in HEIC are not taken yet. Send it as a JPEG."

      assert Repo.aggregate(Message, :count) == 0

      [entry] = upload_entries(view)
      view |> element(~s(button[phx-value-ref="#{entry.ref}"])) |> render_click()
      next_file_fits(view)
    end

    test "when the file is removed from the composer", %{sam_conn: conn} do
      {:ok, view, _} = live(conn, ~p"/rooms/general")
      input = choose(view, [{"a.bin", :binary.copy("x", 600_000)}])
      render_upload(input, "a.bin")

      [entry] = upload_entries(view)
      view |> element(~s(button[phx-value-ref="#{entry.ref}"])) |> render_click()
      next_file_fits(view)
    end

    test "when the page goes away with the file chosen", %{sam: sam, sam_conn: conn} do
      {:ok, view, _} = live(conn, ~p"/rooms/general")
      input = choose(view, [{"a.bin", :binary.copy("x", 600_000)}])
      render_upload(input, "a.bin")
      GenServer.stop(view.pid, :normal)

      assert eventually(fn -> Techat.Uploads.ByteLimiter.reserve(sam.id, 600_000) == :ok end)
    end

    test "a file that went into a message is counted once", %{sam: sam, sam_conn: conn} do
      {:ok, view, _} = live(conn, ~p"/rooms/general")
      input = choose(view, [{"a.bin", :binary.copy("x", 600_000)}])
      render_upload(input, "a.bin")
      send_message(view, "sent")
      assert Repo.aggregate(Message, :count) == 1
      # A pending file makes the keeper's cleanup observable. Only its
      # 400 KB should become available when the page goes away.
      render_upload(choose(view, [{"pending.bin", :binary.copy("y", 400_000)}]), "pending.bin")
      assert Techat.Uploads.ByteLimiter.reserve(sam.id, 1) == {:error, :upload_bytes_exceeded}
      GenServer.stop(view.pid, :normal)

      assert eventually(fn -> Techat.Uploads.ByteLimiter.reserve(sam.id, 400_000) == :ok end)
      assert Techat.Uploads.ByteLimiter.reserve(sam.id, 1) == {:error, :upload_bytes_exceeded}
    end
  end

  defp eventually(fun, tries \\ 50) do
    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(20) && eventually(fun, tries - 1)
    end
  end

  test "hand-made upload events with a wrong shape leave the page alive", %{sam_conn: conn} do
    {:ok, view, _} = live(conn, ~p"/rooms/general")
    render_hook(view, "cancel_upload", %{"ref" => "no-such-ref"})
    render_hook(view, "cancel_upload", %{"ref" => %{"a" => 1}})
    render_hook(view, "cancel_upload", %{})
    render_hook(view, "validate_upload", %{"files" => ["x"]})
    assert Process.alive?(view.pid)
  end

  test "removing a message removes its files for everyone",
       %{sam: sam, sam_conn: sam_conn, rae_conn: rae_conn} do
    {:ok, general} = Chat.get_room(Scope.for_member(sam), "general")

    {:ok, message} =
      Chat.create_message(Scope.for_member(sam), general, %{"body" => "x"}, [
        temp_file(png(), "a.png")
      ])

    [upload] = message.uploads
    {:ok, rae_view, _} = live(rae_conn, ~p"/rooms/general")
    assert has_element?(rae_view, "#message-#{message.id} img")

    {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/general")
    sam_view |> element("#message-#{message.id} button[phx-click=delete]") |> render_click()

    refute has_element?(rae_view, "#message-#{message.id} img")
    assert get(rae_conn, ~p"/uploads/#{upload.id}").status == 404
    assert stored_files() == []
  end

  # The entries and their channel processes, as the LiveView holds them.
  defp upload_entries(view) do
    :sys.get_state(view.pid).socket.assigns.uploads.files.entries
  end

  defp upload_pids(view, ref) do
    conf = :sys.get_state(view.pid).socket.assigns.uploads.files
    [Map.fetch!(conf.entry_refs_to_pids, ref)]
  end
end
