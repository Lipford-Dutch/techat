defmodule TechatWeb.ThreadPanelTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest
  import Ecto.Query, only: [from: 2]

  alias Techat.{Chat, Repo}
  alias Techat.Chat.Message
  alias Techat.Accounts.Scope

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
      rae_conn: sign_in_member(Phoenix.ConnTest.build_conn(), rae)
    }
  end

  defp scope(member), do: Scope.for_member(member)

  defp send_reply(view, body, also \\ "false") do
    view
    |> form("#thread-composer", reply: %{body: body, also_in_room: also})
    |> render_submit()
  end

  defp reply_fixture(member, room, parent, body \\ "A reply") do
    {:ok, reply} =
      Chat.create_message(scope(member), room, %{"body" => body, "parent_id" => parent.id})

    reply
  end

  defp newest_reply,
    do:
      Repo.one(
        from(m in Message, where: not is_nil(m.parent_id), order_by: [desc: m.id], limit: 1)
      )

  describe "two clients" do
    test "a reply appears live in the open thread, and the count and latest replier in the room",
         %{sam_conn: sam_conn, rae_conn: rae_conn, sam: sam, general: general} do
      parent = message_fixture(sam, general, "Shall we ship?")
      {:ok, sam_room, _} = live(sam_conn, ~p"/rooms/general")
      {:ok, sam_thread, _} = live(sam_conn, ~p"/rooms/general/threads/#{parent.id}")
      {:ok, rae_view, _} = live(rae_conn, ~p"/rooms/general/threads/#{parent.id}")

      assert has_element?(rae_view, "#thread-panel h2", "Thread in general")
      assert has_element?(rae_view, "#thread-parent", "Shall we ship?")
      refute has_element?(sam_room, "#thread-link-#{parent.id}")

      send_reply(rae_view, "Yes, **today**")
      reply = newest_reply()
      assert reply.parent_id == parent.id

      assert has_element?(rae_view, "#thread-reply-#{reply.id} strong", "today")
      assert has_element?(sam_thread, "#thread-reply-#{reply.id}", "Rae Lee")
      assert has_element?(sam_room, "#thread-link-#{parent.id}", "1 reply")
      assert has_element?(sam_room, "#thread-link-#{parent.id}", "Rae Lee")
      refute has_element?(sam_room, "#message-#{reply.id}")

      send_reply(sam_thread, "Great")
      assert has_element?(sam_room, "#thread-link-#{parent.id}", "2 replies")
      assert has_element?(sam_room, "#thread-link-#{parent.id}", "Sam Taylor")
      assert has_element?(rae_view, "#thread-count", "2 replies")
    end

    test "a reply edited and removed in the panel reaches the other client",
         %{sam_conn: sam_conn, rae_conn: rae_conn, sam: sam, general: general} do
      parent = message_fixture(sam, general)
      {:ok, rae_view, _} = live(rae_conn, ~p"/rooms/general/threads/#{parent.id}")
      {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/general/threads/#{parent.id}")
      send_reply(rae_view, "First go")
      reply = newest_reply()

      rae_view
      |> element("#thread-reply-#{reply.id} button[phx-click=thread_edit]")
      |> render_click()

      rae_view
      |> form("#thread-edit-form-#{reply.id}", message: %{body: "Second go"})
      |> render_submit()

      assert has_element?(sam_view, "#thread-reply-#{reply.id}", "Second go")
      assert has_element?(sam_view, "#thread-reply-#{reply.id}", "edited")
      refute has_element?(sam_view, "#thread-reply-#{reply.id} button[phx-click=thread_edit]")

      rae_view
      |> element("#thread-reply-#{reply.id} button[phx-click=thread_delete]")
      |> render_click()

      assert has_element?(sam_view, "#thread-reply-#{reply.id}", "This message was removed.")
    end
  end

  describe "one level deep" do
    test "a reply's URL opens its parent, and a reply sent there joins the parent",
         %{sam_conn: sam_conn, sam: sam, rae: rae, general: general} do
      parent = message_fixture(sam, general, "Top")
      first = reply_fixture(rae, general, parent)
      {:ok, view, _} = live(sam_conn, ~p"/rooms/general/threads/#{first.id}")

      assert has_element?(view, "#thread-parent", "Top")
      send_reply(view, "Nested?")
      assert newest_reply().parent_id == parent.id
    end

    test "a hand-sent event cannot pick another parent",
         %{sam_conn: sam_conn, sam: sam, rae: rae, general: general} do
      parent = message_fixture(sam, general)
      first = reply_fixture(rae, general, parent)
      other = message_fixture(sam, general, "Other")
      {:ok, view, _} = live(sam_conn, ~p"/rooms/general/threads/#{parent.id}")

      render_hook(view, "thread_send", %{
        "reply" => %{"body" => "sneaky", "parent_id" => to_string(other.id)}
      })

      assert newest_reply().parent_id == parent.id

      {:ok, room, _} = live(sam_conn, ~p"/rooms/general")

      # Room events naming a reply kept to its thread do not put it in the room.
      mine = newest_reply()

      for {event, params} <- [
            {"edit", %{"id" => mine.id}},
            {"cancel_edit", %{"id" => mine.id}},
            {"save_edit", %{"message_id" => mine.id, "message" => %{"body" => " "}}}
          ] do
        render_hook(room, event, params)
      end

      refute has_element?(room, "#message-#{mine.id}")

      render_hook(room, "send", %{"message" => %{"body" => "flat", "parent_id" => first.id}})
      flat = Repo.one(from(m in Message, where: m.body == "flat"))
      assert flat.parent_id == nil
      assert Repo.get!(Message, other.id).reply_count == 0
    end
  end

  describe "access" do
    test "a non-member of a private room cannot open, read or post to its threads",
         %{sam: sam, rae_conn: rae_conn, rae: rae, general: general} do
      private = room_fixture(sam, kind: "private", name: "Secret")
      parent = message_fixture(sam, private, "classified")
      reply_fixture(sam, private, parent, "also classified")

      {404, _, _} =
        assert_error_sent(404, fn ->
          get(rae_conn, ~p"/rooms/#{private.slug}/threads/#{parent.id}")
        end)

      assert_raise TechatWeb.NotFoundError, fn ->
        live(rae_conn, ~p"/rooms/#{private.slug}/threads/#{parent.id}")
      end

      # From a room she can read, a private message's id is not a thread.
      assert_error_sent(404, fn -> get(rae_conn, ~p"/rooms/general/threads/#{parent.id}") end)

      {:ok, view, _} = live(rae_conn, ~p"/rooms/general")
      refute render(view) =~ "classified"
      assert {:error, :not_found} = Chat.subscribe_room(scope(rae), private)

      # A hand-sent thread event with no thread open does nothing.
      render_hook(view, "thread_send", %{"reply" => %{"body" => "x"}})
      render_hook(view, "thread_edit", %{"id" => parent.id})
      assert Repo.get!(Message, parent.id).reply_count == 1
      assert Repo.aggregate(Message, :count) == 2
      _ = general
    end

    test "a thread that does not exist answers 404 by URL", %{sam_conn: sam_conn} do
      assert_error_sent(404, fn -> get(sam_conn, ~p"/rooms/general/threads/999999") end)
      assert_error_sent(404, fn -> get(sam_conn, "/rooms/general/threads/abc") end)
      assert_error_sent(404, fn -> get(sam_conn, "/rooms/general/threads/1e3") end)
    end

    test "following a link to a thread that is gone keeps the room and says so",
         %{sam_conn: sam_conn} do
      {:ok, view, _} = live(sam_conn, ~p"/rooms/general")
      render_patch(view, ~p"/rooms/general/threads/999999")
      assert_patch(view, ~p"/rooms/general")
      assert render(view) =~ "That thread is not there."
    end
  end

  describe "also send to the room" do
    test "the reply shows in both places, marked, and is one row",
         %{sam_conn: sam_conn, rae_conn: rae_conn, sam: sam, general: general} do
      parent = message_fixture(sam, general)
      {:ok, sam_room, _} = live(sam_conn, ~p"/rooms/general")
      {:ok, rae_view, _} = live(rae_conn, ~p"/rooms/general/threads/#{parent.id}")

      send_reply(rae_view, "Everyone should see this", "true")
      reply = newest_reply()
      assert reply.also_in_room

      for view <- [sam_room, rae_view] do
        assert has_element?(view, "#message-#{reply.id}", "Everyone should see this")
        assert has_element?(view, "#thread-mark-#{reply.id}", "replied to a thread")
      end

      assert has_element?(rae_view, "#thread-reply-#{reply.id}", "Everyone should see this")
      assert has_element?(sam_room, "#thread-link-#{parent.id}", "1 reply")

      assert Repo.aggregate(
               from(m in Message, where: m.body == "Everyone should see this"),
               :count
             ) == 1

      # The checkbox starts unticked again after sending.
      refute has_element?(rae_view, "#thread-also-in-room[checked]")
    end
  end

  describe "unread state" do
    test "rises for a follower, never for their own reply, and clears on opening",
         %{sam_conn: sam_conn, rae_conn: rae_conn, sam: sam, general: general} do
      parent = message_fixture(sam, general, "Started by Sam")
      {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/general")
      {:ok, rae_view, _} = live(rae_conn, ~p"/rooms/general/threads/#{parent.id}")

      send_reply(rae_view, "From Rae")
      assert has_element?(sam_view, "#threads-unread", "1")
      refute has_element?(rae_view, "#threads-unread")

      sam_view |> element("#thread-link-#{parent.id}") |> render_click()
      assert_patch(sam_view, ~p"/rooms/general/threads/#{parent.id}")
      refute has_element?(sam_view, "#threads-unread")

      # With the thread open, a new reply is read as it arrives.
      send_reply(rae_view, "Another")
      assert has_element?(sam_view, "#thread-count", "2 replies")
      refute has_element?(sam_view, "#threads-unread")
      assert Chat.unread_thread_count(scope(sam)) == 0
    end
  end

  describe "a removed parent" do
    test "keeps its replies and the thread still opens",
         %{sam_conn: sam_conn, rae_conn: rae_conn, sam: sam, rae: rae, general: general} do
      parent = message_fixture(sam, general, "Soon gone")
      reply = reply_fixture(rae, general, parent, "Still here")
      {:ok, sam_room, _} = live(sam_conn, ~p"/rooms/general")
      sam_room |> element("#message-#{parent.id} button[phx-click=delete]") |> render_click()

      assert has_element?(sam_room, "#message-#{parent.id}", "This message was removed.")
      assert has_element?(sam_room, "#thread-link-#{parent.id}", "1 reply")

      {:ok, view, _} = live(rae_conn, ~p"/rooms/general/threads/#{parent.id}")
      assert has_element?(view, "#thread-parent", "This message was removed.")
      assert has_element?(view, "#thread-reply-#{reply.id}", "Still here")
    end
  end

  describe "keyboard" do
    test "closing keeps what is typed in the room composer",
         %{sam_conn: sam_conn, sam: sam, general: general} do
      parent = message_fixture(sam, general)
      {:ok, view, _} = live(sam_conn, ~p"/rooms/general/threads/#{parent.id}")

      # A refused send leaves its text in the room composer; closing the
      # panel must not clear it.
      long = "half a thought " <> String.duplicate("a", Message.body_max())
      view |> form("#composer", message: %{body: long}) |> render_submit()
      assert view |> element("#composer-body") |> render() =~ "half a thought"

      render_hook(view, "close_thread", %{})
      assert_patch(view, ~p"/rooms/general")
      assert view |> element("#composer-body") |> render() =~ "half a thought"
    end

    test "the panel opens from a message, takes focus, and closes by Escape and the button",
         %{sam_conn: sam_conn, sam: sam, general: general} do
      parent = message_fixture(sam, general)
      {:ok, view, _} = live(sam_conn, ~p"/rooms/general")

      view |> element("#reply-in-thread-#{parent.id}") |> render_click()
      assert_patch(view, ~p"/rooms/general/threads/#{parent.id}")
      assert has_element?(view, "#thread-title-#{parent.id}[tabindex='-1'][phx-mounted]")
      # Escape anywhere on the page sends close_thread through the panel's
      # hook (`.ThreadEscape` in thread_components.ex).
      assert has_element?(view, "#thread-panel[phx-hook$='ThreadEscape']")
      render_hook(view, "close_thread", %{})
      assert_patch(view, ~p"/rooms/general")
      assert_push_event(view, "thread:closed", %{id: id})
      assert id == parent.id
      refute has_element?(view, "#thread-panel")

      render_patch(view, ~p"/rooms/general/threads/#{parent.id}")
      assert has_element?(view, "#thread-close[aria-label='Close the thread']")
      view |> element("#thread-close") |> render_click()
      assert_patch(view, ~p"/rooms/general")
      assert_push_event(view, "thread:closed", %{id: ^id})
    end
  end

  describe "malformed events" do
    test "wrong shapes and unknown names leave the panel working",
         %{sam_conn: sam_conn, sam: sam, general: general} do
      parent = message_fixture(sam, general)
      {:ok, view, _} = live(sam_conn, ~p"/rooms/general/threads/#{parent.id}")

      for {event, params} <- [
            {"thread_send", %{"reply" => "text"}},
            {"thread_send", %{"reply" => %{"body" => ["a"], "also_in_room" => %{}}}},
            {"thread_send", %{}},
            {"thread_edit", %{"id" => %{"x" => 1}}},
            {"thread_edit", %{}},
            {"thread_cancel_edit", %{"id" => [1]}},
            {"thread_save_edit", %{"message_id" => "abc", "message" => "x"}},
            {"thread_delete", %{"id" => nil}},
            {"thread_load_older", %{"x" => 1}},
            {"thread_nonsense", %{}},
            {"close_thread", %{"x" => [1]}}
          ] do
        render_hook(view, event, params)
      end

      assert Repo.get!(Message, parent.id).reply_count == 0
      render_patch(view, ~p"/rooms/general/threads/#{parent.id}")
      send_reply(view, "still works")
      assert has_element?(view, "#thread-count", "1 reply")
    end

    test "a blank or too long reply keeps the text and says why",
         %{sam_conn: sam_conn, sam: sam, general: general} do
      parent = message_fixture(sam, general)
      {:ok, view, _} = live(sam_conn, ~p"/rooms/general/threads/#{parent.id}")

      long = String.duplicate("a", Message.body_max() + 1)
      html = send_reply(view, long)
      assert html =~ "Shorten it to 10,000 or fewer"
      assert has_element?(view, "#thread-composer-body", long)

      assert send_reply(view, "   ") =~ "Write something before sending."
    end

    test "posting too fast is refused, says so and keeps the text",
         %{sam_conn: sam_conn, sam: sam, general: general} do
      parent = message_fixture(sam, general)
      Application.put_env(:techat, Techat.Chat.PostLimiter, per_member: 2, window_seconds: 10)

      on_exit(fn ->
        Application.put_env(:techat, Techat.Chat.PostLimiter, per_member: 1_000_000)
      end)

      {:ok, view, _} = live(sam_conn, ~p"/rooms/general/threads/#{parent.id}")
      send_reply(view, "one")
      html = send_reply(view, "two, too soon")

      assert html =~ "You are posting too fast. Wait a few seconds and send again."
      assert view |> element("#thread-composer-body") |> render() =~ "two, too soon"
      refute Repo.get_by(Message, body: "two, too soon")
    end

    test "a too-nested reply is refused and the text stays",
         %{sam_conn: sam_conn, sam: sam, general: general} do
      parent = message_fixture(sam, general)
      {:ok, view, _} = live(sam_conn, ~p"/rooms/general/threads/#{parent.id}")
      nested = String.duplicate(">", 60) <> " deep"

      assert send_reply(view, nested) =~ "too much nested formatting"
      assert view |> element("#thread-composer-body") |> render() =~ "deep"
    end

    test "removing a reply in the panel updates the count in the room",
         %{sam_conn: sam_conn, rae_conn: rae_conn, sam: sam, general: general} do
      parent = message_fixture(sam, general)
      {:ok, room, _} = live(sam_conn, ~p"/rooms/general")
      {:ok, view, _} = live(rae_conn, ~p"/rooms/general/threads/#{parent.id}")
      send_reply(view, "keep")
      send_reply(view, "drop")
      drop = newest_reply()
      assert has_element?(room, "#thread-link-#{parent.id}", "2 replies")

      view
      |> element("#thread-reply-#{drop.id} button[phx-click=thread_delete]")
      |> render_click()

      assert has_element?(room, "#thread-link-#{parent.id}", "1 reply")
      assert has_element?(view, "#thread-count", "1 reply")
    end

    test "events naming someone else's reply, a removed one or one in another thread are ignored",
         %{sam_conn: sam_conn, sam: sam, rae: rae, general: general} do
      parent = message_fixture(sam, general)
      other = message_fixture(sam, general)
      theirs = reply_fixture(rae, general, parent, "Rae's")
      elsewhere = reply_fixture(sam, general, other, "Other thread")
      gone = reply_fixture(sam, general, parent, "Gone")
      {:ok, _} = Chat.delete_message(scope(sam), gone.id)
      {:ok, view, _} = live(sam_conn, ~p"/rooms/general/threads/#{parent.id}")

      for id <- [theirs.id, elsewhere.id, gone.id, parent.id] do
        render_hook(view, "thread_edit", %{"id" => id})
        render_hook(view, "thread_delete", %{"id" => id})

        render_hook(view, "thread_save_edit", %{"message_id" => id, "message" => %{"body" => "x"}})

        refute has_element?(view, "#thread-edit-form-#{id}")
      end

      assert Repo.get!(Message, theirs.id).body == "Rae's"
      assert Repo.get!(Message, elsewhere.id).body == "Other thread"
      assert Repo.get!(Message, parent.id).deleted_at == nil
    end
  end

  describe "a room page with many threads" do
    test "loads with the same number of queries for 5 or 50 threaded parents",
         %{sam_conn: sam_conn, sam: sam, rae: rae, owner: owner, general: general} do
      threads = fn n ->
        for i <- 1..n do
          parent = message_fixture(sam, general)
          reply_fixture(Enum.at([sam, rae, owner], rem(i, 3)), general, parent)
        end
      end

      threads.(5)
      {{:ok, first, _}, few} = count_queries([], fn -> live(sam_conn, ~p"/rooms/general") end)
      threads.(45)

      # The page already open is still taking in the new replies; only the
      # new page's queries count.
      {{:ok, _, _}, many} =
        count_queries([first.pid], fn -> live(sam_conn, ~p"/rooms/general") end)

      assert many == few
    end
  end

  # Runs `fun` and counts the Repo queries run meanwhile by any process but `skip`.
  defp count_queries(skip, fun) do
    me = self()
    ref = make_ref()
    id = "count-queries-#{inspect(ref)}"

    :telemetry.attach(
      id,
      [:techat, :repo, :query],
      fn _, _, _, _ ->
        # Ecto runs preloads in tasks; `$callers` names the process they work for.
        callers = [self() | Process.get(:"$callers", [])]
        if Enum.all?(callers, &(&1 not in skip)), do: send(me, {ref, :q})
      end,
      nil
    )

    result = fun.()
    :telemetry.detach(id)
    {result, drain(ref, 0)}
  end

  defp drain(ref, n) do
    receive do
      {^ref, :q} -> drain(ref, n + 1)
    after
      0 -> n
    end
  end
end
