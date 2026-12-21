defmodule TechatWeb.UnreadComposerTest do
  @moduledoc "Issue #84: unread, read marking, edits kept through redraws, thread typing."
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Techat.Chat
  alias Techat.Chat.Messages
  alias Techat.Accounts.Scope

  setup %{conn: conn} do
    owner_fixture(%{"name" => "Olive Owner"})
    sam = member_fixture(%{"name" => "Sam Taylor"})
    rae = member_fixture(%{"name" => "Rae Lee"})
    {:ok, general} = Chat.get_room(Scope.for_member(sam), "general")

    %{
      sam: sam,
      rae: rae,
      general: general,
      sam_conn: sign_in_member(conn, sam),
      rae_conn: sign_in_member(Phoenix.ConnTest.build_conn(), rae)
    }
  end

  defp scope(member), do: Scope.for_member(member)

  defp stop_view(view) do
    ref = Process.monitor(view.pid)
    GenServer.stop(view.pid, :normal)
    assert_receive {:DOWN, ^ref, :process, _, _}
  end

  describe "opening a room with more than a page unread" do
    test "opens at the first unread message with the New line, read only once the end is reached",
         %{rae_conn: rae_conn, rae: rae, sam: sam, general: general} do
      read = message_fixture(sam, general, "already read")
      :ok = Chat.mark_read(scope(rae), general, read.id)
      first_new = message_fixture(sam, general, "first new")
      many_messages(sam, general, 69)

      {:ok, view, _} = live(rae_conn, ~p"/rooms/general")
      assert has_element?(view, "#message-#{first_new.id} #new-line")
      assert has_element?(view, "#message-scroller[data-focus='#{first_new.id}']")
      assert has_element?(view, "#message-scroller[data-caught-up=false]")
      # Everything after it is on the page, so its end can be reached.
      refute has_element?(view, "#room-not-latest")
      assert has_element?(view, "#unread-#{general.id}", "70")

      render_hook(view, "window_focus", %{"focused" => true})
      assert has_element?(view, "#unread-#{general.id}", "70")
      send(view.pid, :flush_read)
      render(view)
      assert Chat.last_read_id(scope(rae), general) == read.id

      render_hook(view, "caught_up", %{})
      refute has_element?(view, "#unread-#{general.id}")
      stop_view(view)
      assert Chat.last_read_id(scope(rae), general) > first_new.id
    end

    test "someone reading an open room they have not joined opens it at the newest",
         %{rae_conn: rae_conn, sam: sam} do
      room = room_fixture(sam, name: "Not joined")
      many_messages(sam, room, 70)
      {:ok, view, _} = live(rae_conn, ~p"/rooms/#{room.slug}")
      refute has_element?(view, "#message-scroller[data-focus]")
      refute has_element?(view, "#room-not-latest")
      assert has_element?(view, "#message-scroller[data-caught-up=true]")
    end

    test "a page or less unread opens at the newest, read at once",
         %{rae_conn: rae_conn, rae: rae, sam: sam, general: general} do
      read = message_fixture(sam, general, "already read")
      :ok = Chat.mark_read(scope(rae), general, read.id)
      first_new = message_fixture(sam, general, "first new")
      many_messages(sam, general, 10)

      {:ok, view, _} = live(rae_conn, ~p"/rooms/general")
      assert has_element?(view, "#message-#{first_new.id} #new-line")
      refute has_element?(view, "#message-scroller[data-focus]")
      refute has_element?(view, "#unread-#{general.id}")
    end
  end

  describe "messages that arrive while scrolled up" do
    test "stay unread, and the pill says how many came", %{
      rae_conn: rae_conn,
      rae: rae,
      sam: sam,
      general: general
    } do
      {:ok, view, _} = live(rae_conn, ~p"/rooms/general")
      seen = message_fixture(sam, general, "seen at the bottom")
      refute has_element?(view, "#unread-#{general.id}")
      assert has_element?(view, "#jump-to-latest", "Jump to latest")

      render_hook(view, "at_bottom", %{"at_bottom" => false})
      for n <- 1..3, do: message_fixture(sam, general, "arrived #{n}")
      # Her own message is read, and is not one that "arrived".
      message_fixture(rae, general, "mine")

      assert has_element?(view, "#unread-#{general.id}", "3")
      assert has_element?(view, "#jump-to-latest", "3 new messages")
      assert page_title(view) =~ "(3) "
      assert Chat.last_read_id(scope(rae), general) == seen.id

      render_hook(view, "at_bottom", %{"at_bottom" => true})
      refute has_element?(view, "#unread-#{general.id}")
      assert has_element?(view, "#jump-to-latest", "Jump to latest")

      # Hand-sent junk changes nothing.
      for params <- [%{}, %{"at_bottom" => "yes"}, %{"at_bottom" => [1]}],
          do: render_hook(view, "at_bottom", params)

      assert Process.alive?(view.pid)
    end

    test "a page that reconnects scrolled up does not read what it has not seen",
         %{rae_conn: rae_conn, rae: rae, sam: sam, general: general} do
      read = message_fixture(sam, general, "read")
      :ok = Chat.mark_read(scope(rae), general, read.id)
      message_fixture(sam, general, "not seen")

      conn =
        put_connect_params(rae_conn, %{
          "at_bottom" => false,
          "last_message_id" => to_string(read.id)
        })

      {:ok, view, _} = live(conn, ~p"/rooms/general")
      assert has_element?(view, "#unread-#{general.id}", "1")
    end
  end

  describe "an edit in progress" do
    test "survives a work status redraw, a pin, a reply and loading older messages",
         %{rae_conn: rae_conn, rae: rae, sam: sam, general: general} do
      mine = message_fixture(rae, general, "my message")
      many_messages(sam, general, 49)

      {:ok, view, _} = live(rae_conn, ~p"/rooms/general")
      view |> element("#message-#{mine.id} button[phx-click=edit]") |> render_click()
      assert has_element?(view, "#edit-form-#{mine.id}")
      assert has_element?(view, "#edit-body-#{mine.id}[data-draft]")

      Messages.reannounce(mine.id)
      assert has_element?(view, "#edit-form-#{mine.id}")

      {:ok, _} = Chat.pin_message(scope(sam), mine.id)
      assert has_element?(view, "#edit-form-#{mine.id}")

      {:ok, _} =
        Chat.create_message(scope(sam), general, %{"body" => "r", "parent_id" => mine.id})

      assert has_element?(view, "#edit-form-#{mine.id}")

      message_fixture(sam, general, "older first")
      # The edited message is the oldest on the page; older ones come above it.
      _ = render_click(view, "load_older", %{})
      assert has_element?(view, "#edit-form-#{mine.id}")

      view |> element("#edit-form-#{mine.id}") |> render_submit(%{message: %{body: "fixed"}})
      refute has_element?(view, "#edit-form-#{mine.id}")
      assert has_element?(view, "#message-#{mine.id}", "fixed")
    end

    test "comes back after a reconnect", %{rae_conn: rae_conn, rae: rae, general: general} do
      mine = message_fixture(rae, general, "my message")

      conn = put_connect_params(rae_conn, %{"editing" => [to_string(mine.id), "junk", 99_999]})
      {:ok, view, _} = live(conn, ~p"/rooms/general")
      assert has_element?(view, "#edit-form-#{mine.id}")

      for bad <- ["1", %{"a" => 1}, nil] do
        conn = put_connect_params(rae_conn, %{"editing" => bad})
        {:ok, view, _} = live(conn, ~p"/rooms/general")
        refute has_element?(view, "#edit-form-#{mine.id}")
      end

      _ = view
    end

    test "of someone else's message is not opened by a reconnect", %{
      rae_conn: rae_conn,
      sam: sam,
      general: general
    } do
      theirs = message_fixture(sam, general, "not hers")
      conn = put_connect_params(rae_conn, %{"editing" => [to_string(theirs.id)]})
      {:ok, view, _} = live(conn, ~p"/rooms/general")
      refute has_element?(view, "#edit-form-#{theirs.id}")
    end

    test "of a reply survives its redraw in the thread panel",
         %{rae_conn: rae_conn, rae: rae, sam: sam, general: general} do
      parent = message_fixture(sam, general, "parent")

      {:ok, reply} =
        Chat.create_message(scope(rae), general, %{"body" => "my reply", "parent_id" => parent.id})

      {:ok, view, _} = live(rae_conn, ~p"/rooms/general/threads/#{parent.id}")
      view |> element("#thread-reply-#{reply.id} button[phx-click=thread_edit]") |> render_click()
      assert has_element?(view, "#thread-edit-form-#{reply.id}")

      Messages.reannounce(reply.id)
      assert has_element?(view, "#thread-edit-form-#{reply.id}")

      {:ok, _, _} = Chat.toggle_reaction(scope(sam), reply.id, "thumbs_up")
      assert has_element?(view, "#thread-edit-form-#{reply.id}")
    end
  end

  describe "the mentions page" do
    test "opens a mention in a reply at the reply", %{
      rae_conn: rae_conn,
      sam: sam,
      general: general
    } do
      parent = message_fixture(sam, general, "parent")

      {:ok, reply} =
        Chat.create_message(scope(sam), general, %{
          "body" => "over to @Rae Lee",
          "parent_id" => parent.id
        })

      {:ok, view, _} = live(rae_conn, ~p"/mentions")

      assert has_element?(
               view,
               ~s(#mention-#{reply.id} a[href="/rooms/general/threads/#{parent.id}?at=#{reply.id}"])
             )
    end
  end

  describe "a thread line" do
    test "formats the last reply as a list time with full local title and ISO datetime",
         %{rae_conn: rae_conn, sam: sam, general: general} do
      parent = message_fixture(sam, general, "parent")

      {:ok, reply} =
        Chat.create_message(scope(sam), general, %{"body" => "r", "parent_id" => parent.id})

      {:ok, view, _} = live(rae_conn, ~p"/rooms/general")
      shown = view |> element("#thread-link-#{parent.id} time") |> render()
      assert shown =~ ~s(datetime="#{TechatWeb.Times.iso(reply.inserted_at)}")
      assert shown =~ ~s(title="#{TechatWeb.Times.full(reply.inserted_at, "Etc/UTC", :h24)}")

      assert shown =~
               ~r/>\s*#{Regex.escape(TechatWeb.Times.short(reply.inserted_at, "Etc/UTC", :h24))}\s*</
    end
  end

  describe "typing in a thread" do
    test "typing in the room's composer still reaches another member's room page", %{
      sam_conn: sam_conn,
      rae_conn: rae_conn
    } do
      {:ok, sam_room, _} = live(sam_conn, ~p"/rooms/general")
      {:ok, rae_room, _} = live(rae_conn, ~p"/rooms/general")
      render_hook(sam_room, "typing", %{})
      assert has_element?(rae_room, "#typing", "Sam Taylor is typing")
      refute has_element?(rae_room, "#thread-typing")
    end

    test "shows in that thread's panel only", %{
      sam_conn: sam_conn,
      rae_conn: rae_conn,
      sam: sam,
      general: general
    } do
      parent = message_fixture(sam, general, "parent")
      other = message_fixture(sam, general, "another thread")
      {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/general/threads/#{parent.id}")
      {:ok, rae_room, _} = live(rae_conn, ~p"/rooms/general")
      {:ok, rae_thread, _} = live(rae_conn, ~p"/rooms/general/threads/#{parent.id}")
      {:ok, rae_other, _} = live(rae_conn, ~p"/rooms/general/threads/#{other.id}")

      render_hook(sam_view, "thread_typing", %{})
      assert has_element?(rae_thread, "#thread-typing", "Sam Taylor is typing")
      refute has_element?(rae_other, "#thread-typing", "Sam Taylor")
      # A thread's typing never reaches the room's line.
      refute has_element?(rae_room, "#typing", "Sam Taylor")
      refute has_element?(rae_thread, "#typing", "Sam Taylor")

      # In the room's composer it is the room's.
      render_hook(sam_view, "typing", %{})
      assert has_element?(rae_room, "#typing", "Sam Taylor is typing")

      # With no thread open it says nothing anywhere.
      {:ok, sam_room, _} = live(sam_conn, ~p"/rooms/general")
      render_hook(sam_room, "thread_typing", %{})
      assert Process.alive?(sam_room.pid)
    end
  end
end
