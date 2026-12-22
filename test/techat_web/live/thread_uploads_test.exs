defmodule TechatWeb.ThreadUploadsTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest
  require Ecto.Query

  alias Techat.{Chat, Repo}
  alias Techat.Accounts.Scope
  alias Techat.Chat.Message
  alias Techat.Uploads.Upload

  setup %{conn: conn} do
    owner = owner_fixture()
    sam = member_fixture(%{"name" => "Sam Taylor"})
    rae = member_fixture(%{"name" => "Rae Lee"})

    %{
      owner: owner,
      sam: sam,
      rae: rae,
      sam_conn: sign_in_member(conn, sam),
      rae_conn: sign_in_member(Phoenix.ConnTest.build_conn(), rae)
    }
  end

  defp choose(view, files) do
    file_input(
      view,
      "#thread-attach-form",
      :reply_files,
      for(
        {name, content} <- files,
        do: %{name: name, content: content, type: MIME.from_path(name)}
      )
    )
  end

  defp send_reply(view, body, also \\ "false") do
    view
    |> form("#thread-composer", reply: %{body: body, also_in_room: also})
    |> render_submit()
  end

  defp newest_reply do
    Message
    |> Ecto.Query.where([m], not is_nil(m.parent_id))
    |> Ecto.Query.last()
    |> Repo.one()
    |> Repo.preload(:uploads)
  end

  test "a reply carries files like a room message, and the other client sees them",
       %{sam: sam, sam_conn: sam_conn, rae_conn: rae_conn} do
    {:ok, general} = Chat.get_room(Scope.for_member(sam), "general")
    parent = message_fixture(sam, general, "Parent")

    {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/general/threads/#{parent.id}")
    {:ok, rae_view, _} = live(rae_conn, ~p"/rooms/general/threads/#{parent.id}")
    assert has_element?(sam_view, "#thread-attach-button[aria-label='Attach files']")
    assert has_element?(sam_view, "#thread-composer[phx-drop-target]")

    input = choose(sam_view, [{"shot.png", png()}, {"notes.txt", "notes"}])
    render_upload(input, "shot.png")
    render_upload(input, "notes.txt")
    assert has_element?(sam_view, "#thread-chosen-files li", "notes.txt")

    send_reply(sam_view, "", "true")

    reply = newest_reply()
    assert reply.parent_id == parent.id
    assert reply.body == ""
    image = Enum.find(reply.uploads, &(&1.original_name == "shot.png"))
    notes = Enum.find(reply.uploads, &(&1.original_name == "notes.txt"))
    refute has_element?(sam_view, "#thread-chosen-files")

    assert has_element?(
             rae_view,
             ~s(#thread-replies img[data-src="/uploads/#{image.id}"][alt="shot.png"])
           )

    assert has_element?(rae_view, ~s(#thread-replies a[href="/uploads/#{notes.id}"]), "notes.txt")

    # Also sent to the room: shown twice on the page, with ids kept apart.
    assert has_element?(rae_view, "#thread-upload-open-#{image.id}")
    assert has_element?(rae_view, "#room-upload-open-#{image.id}")

    assert response(get(rae_conn, ~p"/uploads/#{image.id}"), 200) == png()
  end

  test "the thread composer refuses an oversize file and keeps the reply",
       %{sam: sam, sam_conn: conn} do
    put_upload_config(max_upload_mb: 1)
    {:ok, general} = Chat.get_room(Scope.for_member(sam), "general")
    parent = message_fixture(sam, general, "Parent")
    {:ok, view, _} = live(conn, ~p"/rooms/general/threads/#{parent.id}")

    input = choose(view, [{"big.bin", :binary.copy("x", 1_000_001)}])
    render_upload(input, "big.bin")
    assert render(view) =~ "Upload is over 1 MB. Try a smaller file."

    html = send_reply(view, "Keep this reply")
    assert html =~ "Upload is over 1 MB. Try a smaller file."
    assert has_element?(view, "#thread-composer-body", "Keep this reply")
    assert newest_reply() == nil

    [entry] = :sys.get_state(view.pid).socket.assigns.uploads.reply_files.entries

    view
    |> element(~s(#thread-chosen-files button[phx-value-ref="#{entry.ref}"]))
    |> render_click()

    send_reply(view, "Keep this reply")
    assert %Message{body: "Keep this reply"} = newest_reply()
  end

  test "a refused reply gives back the bytes its files counted",
       %{sam: sam, sam_conn: conn} do
    put_upload_config(max_upload_mb_per_hour: 1)
    {:ok, general} = Chat.get_room(Scope.for_member(sam), "general")
    parent = message_fixture(sam, general, "Parent")
    {:ok, view, _} = live(conn, ~p"/rooms/general/threads/#{parent.id}")

    input = choose(view, [{"photo.jpg", heic() <> :binary.copy("x", 600_000)}])
    render_upload(input, "photo.jpg")
    assert send_reply(view, "refused") =~ "iPhone photos in HEIC are not taken yet."
    assert newest_reply() == nil

    [entry] = :sys.get_state(view.pid).socket.assigns.uploads.reply_files.entries

    view
    |> element(~s(#thread-chosen-files button[phx-value-ref="#{entry.ref}"]))
    |> render_click()

    input = choose(view, [{"next.bin", :binary.copy("x", 600_000)}])
    render_upload(input, "next.bin")
    send_reply(view, "next")
    assert %Message{body: "next"} = newest_reply()
  end

  test "a file in a reply in a private room is served only to its members",
       %{owner: owner, sam: sam, rae_conn: rae_conn, sam_conn: sam_conn} do
    private = room_fixture(owner, %{"kind" => "private"})
    {:ok, _} = Chat.add_member(Scope.for_member(owner), private.id, sam.id)
    parent = message_fixture(owner, private, "Secret parent")

    {:ok, reply} =
      Chat.create_message(Scope.for_member(owner), private, %{"parent_id" => parent.id}, [
        temp_file(png(), "secret.png")
      ])

    [upload] = reply.uploads
    assert get(sam_conn, ~p"/uploads/#{upload.id}").status == 200
    assert get(rae_conn, ~p"/uploads/#{upload.id}").status == 404
    assert get(build_conn(), ~p"/uploads/#{upload.id}").status == 404
  end

  test "removing a reply removes its files", %{sam: sam, sam_conn: conn} do
    {:ok, general} = Chat.get_room(Scope.for_member(sam), "general")
    parent = message_fixture(sam, general, "Parent")

    {:ok, reply} =
      Chat.create_message(Scope.for_member(sam), general, %{"parent_id" => parent.id}, [
        temp_file("x", "x.txt")
      ])

    {:ok, view, _} = live(conn, ~p"/rooms/general/threads/#{parent.id}")
    view |> element("#thread-reply-#{reply.id} button[phx-click=thread_delete]") |> render_click()

    assert Repo.aggregate(Upload, :count) == 0
    assert stored_files() == []
  end

  test "hand-made thread upload events with a wrong shape leave the page alive",
       %{sam: sam, sam_conn: conn} do
    {:ok, general} = Chat.get_room(Scope.for_member(sam), "general")
    parent = message_fixture(sam, general, "Parent")
    {:ok, view, _} = live(conn, ~p"/rooms/general/threads/#{parent.id}")
    render_hook(view, "thread_cancel_upload", %{"ref" => %{"a" => 1}})
    render_hook(view, "thread_cancel_upload", %{"ref" => "nope"})
    render_hook(view, "thread_validate_upload", %{"reply_files" => ["x"]})
    assert Process.alive?(view.pid)
  end
end
