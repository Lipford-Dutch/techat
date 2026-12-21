defmodule TechatWeb.UploadsWithM3Test do
  @moduledoc "Uploads and photos where M3 (direct messages, unread, mentions, presence) meets them."
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Techat.{Chat, Repo, Uploads}
  alias Techat.Accounts.Scope
  alias Techat.Chat.Message

  setup %{conn: conn} do
    owner = owner_fixture(%{"name" => "Olive Owner"})
    sam = member_fixture(%{"name" => "Sam Taylor"})
    rae = member_fixture(%{"name" => "Rae Lee"})
    {:ok, general} = Chat.get_room(Scope.for_member(sam), "general")

    %{
      owner: owner,
      sam: sam,
      rae: rae,
      general: general,
      sam_conn: sign_in_member(conn, sam),
      rae_conn: sign_in_member(build_conn(), rae),
      owner_conn: sign_in_member(build_conn(), owner)
    }
  end

  defp scope(member), do: Scope.for_member(member)

  defp files_only(member, room, attrs \\ %{}) do
    {:ok, message} =
      Chat.create_message(scope(member), room, attrs, [temp_file(png(), "shot.png")])

    message
  end

  describe "direct messages" do
    test "take files from the composer, served to the two people and to nobody else",
         %{sam: sam, rae: rae, sam_conn: sam_conn, rae_conn: rae_conn, owner_conn: owner_conn} do
      {:ok, direct} = Chat.start_direct(scope(sam), [rae.id])
      {:ok, view, _} = live(sam_conn, ~p"/rooms/#{direct.slug}")
      assert has_element?(view, "#attach-button")

      input =
        file_input(view, "#attach-form", :files, [
          %{name: "plan.pdf", content: "%PDF-1.4 plan", type: "application/pdf"}
        ])

      render_upload(input, "plan.pdf")
      view |> form("#composer", message: %{body: ""}) |> render_submit()

      [message] = Repo.all(Message) |> Repo.preload(:uploads)
      [upload] = message.uploads
      assert message.room_id == direct.id

      assert response(get(rae_conn, ~p"/uploads/#{upload.id}"), 200) == "%PDF-1.4 plan"
      assert get(owner_conn, ~p"/uploads/#{upload.id}").status == 404
      assert get(build_conn(), ~p"/uploads/#{upload.id}").status == 404
    end
  end

  describe "a files-only message" do
    test "counts as unread and mentions nobody", %{sam: sam, rae: rae, general: general} do
      message = files_only(sam, general)
      assert message.body == ""
      assert Repo.preload(message, :mentions, force: true).mentions == []
      assert %{messages: 1, mentions: 0} = Chat.unread_counts(scope(rae))[general.id]
    end

    test "shows in the room and in its thread, as parent and as reply",
         %{sam: sam, rae: rae, general: general, rae_conn: rae_conn} do
      parent = files_only(sam, general)
      reply = files_only(rae, general, %{"parent_id" => parent.id, "also_in_room" => "true"})

      {:ok, view, _} = live(rae_conn, ~p"/rooms/general/threads/#{parent.id}")
      [p_upload] = parent.uploads
      [r_upload] = reply.uploads
      assert has_element?(view, "#messages #room-upload-open-#{p_upload.id}")
      assert has_element?(view, "#thread-parent #thread-upload-open-#{p_upload.id}")
      assert has_element?(view, "#thread-replies #thread-upload-open-#{r_upload.id}")
      assert has_element?(view, "#messages #room-upload-open-#{r_upload.id}")

      # The threads page, with a parent that has no text, still renders.
      {:ok, _threads, html} = live(rae_conn, ~p"/threads")
      assert html =~ "general"
    end

    test "edited to add a mention, mentions as any message does",
         %{sam: sam, rae: rae, general: general, rae_conn: rae_conn} do
      message = files_only(sam, general)
      {:ok, _} = Chat.update_message(scope(sam), message.id, %{"body" => "@Rae Lee look"})

      assert %{mentions: 1} = Chat.unread_counts(scope(rae))[general.id]
      {:ok, _view, html} = live(rae_conn, ~p"/mentions")
      assert html =~ "look"

      # Emptying the text again keeps the files and drops the mention.
      {:ok, edited} = Chat.update_message(scope(sam), message.id, %{"body" => ""})
      assert edited.body == ""
      assert %{mentions: 0} = Chat.unread_counts(scope(rae))[general.id]
    end
  end

  describe "the photo shows wherever M3 shows an avatar" do
    setup %{rae: rae} do
      {:ok, rae} = Uploads.set_photo(scope(rae), rae.id, temp_file(png(), "me.png"))
      %{rae: rae, src: ~s(img[src="/photos/#{rae.photo_id}"])}
    end

    test "the room's member list and message author",
         %{rae: rae, general: general, sam_conn: sam_conn, src: src} do
      message_fixture(rae, general, "hello")
      {:ok, view, _} = live(sam_conn, ~p"/rooms/general")
      assert has_element?(view, "#room-member-#{rae.id} [data-status] #{src}")
      assert has_element?(view, "#messages #{src}")
    end

    test "the direct message list and picker", %{sam: sam, rae: rae, sam_conn: sam_conn, src: src} do
      {:ok, direct} = Chat.start_direct(scope(sam), [rae.id])
      {:ok, view, _} = live(sam_conn, ~p"/rooms/general")
      assert has_element?(view, "#direct-link-#{direct.id} #{src}")

      {:ok, picker, _} = live(sam_conn, ~p"/direct/new")
      assert has_element?(picker, "#person-#{rae.id} #{src}")
      picker |> element("#start-group") |> render_click()
      assert has_element?(picker, "#choice-#{rae.id} #{src}")
    end
  end
end
