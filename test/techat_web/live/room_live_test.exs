defmodule TechatWeb.RoomLiveTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest
  import Ecto.Query, only: [from: 2, where: 2]

  alias Techat.{Chat, Repo}
  alias Techat.Chat.Message
  alias Techat.Accounts.{Admin, Scope}
  alias TechatWeb.Times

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

  defp send_message(view, body) do
    view |> form("#composer", message: %{body: body}) |> render_submit()
  end

  defp message_ids(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#messages > li")
    |> LazyHTML.attribute("data-message-id")
    |> Enum.map(&String.to_integer/1)
  end

  describe "two clients in one room" do
    test "one posts and the other sees it; an edit and a delete reach the other",
         %{sam_conn: sam_conn, rae_conn: rae_conn} do
      {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/general")
      {:ok, rae_view, _} = live(rae_conn, ~p"/rooms/general")

      send_message(sam_view, "Hello **there**")
      [message] = Repo.all(Message)

      assert has_element?(rae_view, "#message-#{message.id}", "Hello")
      assert has_element?(rae_view, "#message-#{message.id} strong", "there")
      assert has_element?(rae_view, "#message-#{message.id}", "Sam Taylor")
      assert has_element?(sam_view, "#message-#{message.id}", "Hello")

      sam_view |> element("#message-#{message.id} button[phx-click=edit]") |> render_click()
      assert has_element?(sam_view, "#edit-form-#{message.id}")

      sam_view
      |> form("#edit-form-#{message.id}", message: %{body: "Hello again"})
      |> render_submit()

      assert has_element?(rae_view, "#message-#{message.id}", "Hello again")
      assert has_element?(rae_view, "#message-#{message.id}", "edited")
      refute has_element?(sam_view, "#edit-form-#{message.id}")

      sam_view |> element("#message-#{message.id} button[phx-click=delete]") |> render_click()
      assert has_element?(rae_view, "#message-#{message.id}", "This message was removed.")
      refute has_element?(rae_view, "#message-#{message.id}", "Hello again")
      assert Repo.get!(Message, message.id).body == nil
    end

    test "messages from one author within five minutes form one group; another author starts one",
         %{sam_conn: sam_conn, sam: sam, rae: rae, general: general} do
      message_fixture(sam, general, "first")
      message_fixture(sam, general, "second")
      message_fixture(rae, general, "third")

      {:ok, view, _} = live(sam_conn, ~p"/rooms/general")
      html = render(view)
      authors = html |> LazyHTML.from_fragment() |> LazyHTML.query("#messages .text-author")

      # One name header per group, and one day separator for today.
      # (The avatars carry initials in the same style.)
      names = authors |> Enum.map(&LazyHTML.text/1) |> Enum.reject(&(&1 in ["ST", "RL"]))
      assert names == ["Sam Taylor", "Rae Lee"]
      assert length(Regex.scan(~r/role="separator"\s+aria-label="[A-Z][a-z]+, /, html)) == 1
    end
  end

  describe "reconnecting" do
    test "a client that reconnects gets what it missed, none missing and none twice",
         %{sam_conn: sam_conn, rae_conn: rae_conn, sam: sam, general: general} do
      many_messages(sam, general, 30)
      {:ok, rae_view, _} = live(rae_conn, ~p"/rooms/general")
      held = message_ids(rae_view)
      assert length(held) == 30

      # The client goes away (its LiveView process ends)...
      ref = Process.monitor(rae_view.pid)
      GenServer.stop(rae_view.pid, :normal)
      assert_receive {:DOWN, ^ref, :process, _, _}

      # ...more than a page is posted meanwhile...
      {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/general")
      for n <- 1..60, do: message_fixture(sam, general, "while away #{n}")
      render(sam_view)

      # ...and it comes back saying the newest message it holds.
      conn = put_connect_params(rae_conn, %{"last_message_id" => Enum.max(held)})
      {:ok, rae_view, _} = live(conn, ~p"/rooms/general")
      ids = message_ids(rae_view)
      all_ids = Message |> Repo.all() |> Enum.map(& &1.id)

      assert ids == Enum.uniq(ids)
      assert ids == Enum.sort(ids)
      # Everything after what it held is there, with no gap.
      assert Enum.filter(all_ids, &(&1 > Enum.max(held))) -- ids == []
      assert has_element?(rae_view, "#messages li", "while away 60")
      assert has_element?(rae_view, "#messages li", "while away 1")
    end

    test "a message broadcast twice shows once", %{rae_conn: rae_conn, sam: sam, general: general} do
      {:ok, view, _} = live(rae_conn, ~p"/rooms/general")
      message = message_fixture(sam, general, "once")
      send(view.pid, {:message_created, message})
      assert Enum.count(message_ids(view), &(&1 == message.id)) == 1
    end
  end

  describe "the access rule" do
    setup %{sam: sam} do
      room = room_fixture(sam, name: "Secret", kind: "private")
      message = message_fixture(sam, room, "secret words")
      %{room: room, secret: message}
    end

    test "a non-member gets the same 404 as for a missing room, by URL and by live",
         %{rae_conn: rae_conn, room: room} do
      {404, _, missing} = assert_error_sent(404, fn -> get(rae_conn, ~p"/rooms/no-such-room") end)
      {404, _, private} = assert_error_sent(404, fn -> get(rae_conn, ~p"/rooms/#{room.slug}") end)
      assert missing == private
      refute private =~ "secret words"

      assert_raise TechatWeb.NotFoundError, fn -> live(rae_conn, ~p"/rooms/#{room.slug}") end
      assert_raise TechatWeb.NotFoundError, fn -> live(rae_conn, ~p"/rooms/no-such-room") end
    end

    test "hand-sent events with a private message's id do nothing",
         %{rae_conn: rae_conn, secret: secret} do
      {:ok, view, _} = live(rae_conn, ~p"/rooms/general")

      for event <- ["edit", "cancel_edit", "delete"] do
        render_hook(view, event, %{"id" => secret.id})
      end

      render_hook(view, "save_edit", %{"message_id" => secret.id, "message" => %{"body" => "x"}})

      refute render(view) =~ "secret words"
      assert Repo.get!(Message, secret.id).body == "secret words"
      assert Repo.get!(Message, secret.id).edited_at == nil
    end

    test "a member who leaves stops hearing the room and cannot post or page through it",
         %{sam_conn: sam_conn, sam: sam, rae: rae, rae_conn: rae_conn, room: room} do
      {:ok, _} = Chat.add_member(scope(sam), room.id, rae.id)
      {:ok, view, _} = live(rae_conn, ~p"/rooms/#{room.slug}")
      assert has_element?(view, "#messages", "secret words")

      # Rae leaves from another tab; this tab is sent away.
      {:ok, _} = Chat.leave_room(scope(rae), room.id)
      assert_redirect(view, ~p"/")

      # Nothing posted after that reaches Rae's general page.
      {:ok, general_view, _} = live(rae_conn, ~p"/rooms/general")
      {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/#{room.slug}")
      send_message(sam_view, "after Rae left")
      refute render(general_view) =~ "after Rae left"
    end

    test "a stale page cannot post or load history once its member has left",
         %{rae_conn: rae_conn, sam: sam, rae: rae, room: room} do
      {:ok, _} = Chat.add_member(scope(sam), room.id, rae.id)
      many_messages(sam, room, 60)
      {:ok, view, _} = live(rae_conn, ~p"/rooms/#{room.slug}")

      # Leave without the page hearing of it, as if the signal were lost.
      Repo.delete_all(
        Techat.Chat.Membership
        |> where(member_id: ^rae.id, room_id: ^room.id)
      )

      before = length(message_ids(view))

      html = render_hook(view, "send", %{"message" => %{"body" => "sneaky"}})
      assert html =~ "That is not there any more"
      refute Repo.get_by(Message, body: "sneaky")

      render_hook(view, "load_older", %{})
      assert length(message_ids(view)) == before
    end

    test "a deactivated member's open page is refused, and new requests go to sign-in",
         %{owner: owner, rae: rae, rae_conn: rae_conn} do
      {:ok, view, _} = live(rae_conn, ~p"/rooms/general")

      # Deactivated in the database with nothing told yet: this page stands
      # for one whose disconnect has not landed. The context refuses it.
      now = DateTime.utc_now(:second)

      Repo.update_all(from(m in Techat.Accounts.Member, where: m.id == ^rae.id),
        set: [deactivated_at: now]
      )

      html = render_hook(view, "send", %{"message" => %{"body" => "still here?"}})
      assert html =~ "That is not there any more"
      refute Repo.get_by(Message, body: "still here?")

      Repo.update_all(from(m in Techat.Accounts.Member, where: m.id == ^rae.id),
        set: [deactivated_at: nil]
      )

      # Deactivating for real sends the open page to sign-in at once.
      {:ok, _} = Admin.deactivate_member(scope(owner), rae.id)
      assert_redirect(view, ~p"/sign-in")
      assert redirected_to(get(rae_conn, ~p"/rooms/general")) == ~p"/sign-in"
    end
  end

  describe "the composer" do
    test "a blank or too long message is refused, says why and keeps the text",
         %{sam_conn: sam_conn} do
      {:ok, view, _} = live(sam_conn, ~p"/rooms/general")

      long = String.duplicate("a", 10_001)
      html = send_message(view, long)

      assert html =~
               "This message is 10,001 characters. Shorten it to 10,000 or fewer and try again."

      assert view |> element("#composer-body") |> render() =~ long

      html = send_message(view, "   ")
      assert html =~ "Write something before sending."
      assert Repo.aggregate(Message, :count) == 0

      html = send_message(view, "fine")
      refute html =~ "Write something before sending."
      assert Repo.aggregate(Message, :count) == 1
    end

    test "only the author can edit or delete, even by a hand-sent event",
         %{rae_conn: rae_conn, sam: sam, general: general} do
      message = message_fixture(sam, general, "Sam's words")
      {:ok, view, _} = live(rae_conn, ~p"/rooms/general")

      refute has_element?(view, "#message-#{message.id} button[phx-click=edit]")
      refute has_element?(view, "#message-#{message.id} button[phx-click=delete]")

      render_hook(view, "edit", %{"id" => message.id})
      refute has_element?(view, "#edit-form-#{message.id}")

      render_hook(view, "save_edit", %{
        "message_id" => message.id,
        "message" => %{"body" => "Rae's"}
      })

      render_hook(view, "delete", %{"id" => message.id})

      stored = Repo.get!(Message, message.id)
      assert stored.body == "Sam's words"
      assert stored.deleted_at == nil
      assert has_element?(view, "#message-#{message.id}", "Sam's words")
    end

    test "hand-sent events with missing keys or the wrong shapes leave the room page alive",
         %{sam_conn: sam_conn, sam: sam, general: general} do
      message = message_fixture(sam, general, "keep me")
      {:ok, view, _} = live(sam_conn, ~p"/rooms/general")

      for {event, params} <- [
            {"send", %{}},
            {"send", %{"message" => "text"}},
            {"send", %{"message" => %{"body" => %{"nested" => "x"}}}},
            {"send", %{"message" => %{"body" => ["a", "b"]}}},
            {"edit", %{}},
            {"edit", %{"id" => "not-a-number"}},
            {"edit", %{"id" => %{"a" => 1}}},
            {"cancel_edit", %{}},
            {"cancel_edit", %{"id" => [1]}},
            {"save_edit", %{}},
            {"save_edit", %{"message_id" => "x", "message" => "y"}},
            {"save_edit", %{"message_id" => message.id, "message" => %{"body" => [1]}}},
            {"save_edit", %{"message" => %{"body" => "no id"}}},
            {"delete", %{"id" => "99999999999999999999999"}},
            {"delete", %{}},
            {"rename", %{}},
            {"rename", %{"room" => "x"}},
            {"rename", %{"room" => %{"name" => %{"x" => 1}}}},
            {"archive", %{}},
            {"unarchive", %{"x" => [1]}},
            {"join", %{}},
            {"add_member", %{}},
            {"add_member", %{"member_id" => ["1"]}},
            {"load_older", ["not", "a", "map"]},
            {"no_such_event", %{"x" => 1}}
          ] do
        render_hook(view, event, params)
      end

      assert Process.alive?(view.pid)
      assert has_element?(view, "#composer", "Write something before sending.")
      assert Repo.get!(Message, message.id).body == "keep me"
      assert Repo.aggregate(Message, :count) == 1
      {:ok, general} = Chat.get_room(scope(sam), "general")
      assert general.name == "general"
      assert general.archived_at == nil

      # Leave takes no params, so any shape simply leaves.
      render_hook(view, "leave", %{"x" => %{}})
      assert_redirect(view, ~p"/")
    end

    test "an archived room shows no composer and refuses a hand-sent post",
         %{sam_conn: sam_conn, sam: sam} do
      room = room_fixture(sam, name: "Old")
      {:ok, _} = Chat.archive_room(scope(sam), room.id)
      {:ok, view, _} = live(sam_conn, ~p"/rooms/#{room.slug}")

      refute has_element?(view, "#composer")
      assert has_element?(view, "#composer-closed", "archived")

      render_hook(view, "send", %{"message" => %{"body" => "hello"}})
      assert Repo.aggregate(Message, :count) == 0
    end

    test "an open room shows Join instead of the composer to a non-member",
         %{rae_conn: rae_conn, sam: sam} do
      room = room_fixture(sam, name: "Open")
      {:ok, view, _} = live(rae_conn, ~p"/rooms/#{room.slug}")
      refute has_element?(view, "#composer")
      view |> element("#composer-closed button", "Join room") |> render_click()
      assert has_element?(view, "#composer")
      assert has_element?(view, "#room-list", "Open")
    end
  end

  describe "round 2" do
    test "a failed save_edit of your own message from another room changes nothing here",
         %{sam_conn: sam_conn, sam: sam} do
      other = room_fixture(sam, name: "Elsewhere")
      message = message_fixture(sam, other, "from elsewhere")
      {:ok, view, _} = live(sam_conn, ~p"/rooms/general")

      # Blank, so the update fails; before the fix its error put the message on this page.
      render_hook(view, "save_edit", %{"message_id" => message.id, "message" => %{"body" => " "}})
      refute has_element?(view, "#message-#{message.id}")
      render_hook(view, "edit", %{"id" => message.id})
      render_hook(view, "cancel_edit", %{"id" => message.id})
      refute has_element?(view, "#message-#{message.id}")

      # Nor does a good one, or a delete, act on another room from this page.
      render_hook(view, "save_edit", %{"message_id" => message.id, "message" => %{"body" => "x"}})
      render_hook(view, "delete", %{"id" => message.id})
      stored = Repo.get!(Message, message.id)
      assert stored.body == "from elsewhere"
      assert stored.deleted_at == nil
    end

    test "posting too fast is refused, says so and keeps the text", %{sam_conn: sam_conn} do
      Application.put_env(:techat, Techat.Chat.PostLimiter, per_member: 2, window_seconds: 10)

      on_exit(fn ->
        Application.put_env(:techat, Techat.Chat.PostLimiter, per_member: 1_000_000)
      end)

      {:ok, view, _} = live(sam_conn, ~p"/rooms/general")

      send_message(view, "one")
      send_message(view, "two")
      html = send_message(view, "three, too soon")

      assert html =~ "You are posting too fast. Wait a few seconds and send again."
      assert view |> element("#composer-body") |> render() =~ "three, too soon"
      refute Repo.get_by(Message, body: "three, too soon")
    end

    test "a blank-looking message is refused as blank and the text stays", %{sam_conn: sam_conn} do
      {:ok, view, _} = live(sam_conn, ~p"/rooms/general")
      html = send_message(view, "\u2800\u3164\u200B")
      assert html =~ "Write something before sending."
      assert view |> element("#composer-body") |> render() =~ "\u2800"
      assert Repo.aggregate(Message, :count) == 0
    end

    test "the last member of a private room is told to archive instead of leaving",
         %{sam_conn: sam_conn, sam: sam} do
      room = room_fixture(sam, name: "Solo", kind: "private")
      {:ok, view, _} = live(sam_conn, ~p"/rooms/#{room.slug}")

      html = view |> element("button", "Leave room") |> render_click()
      assert html =~ "You are the last member. Archive the room instead of leaving it."
      assert has_element?(view, "#room-list", "Solo")
      assert Chat.member?(scope(sam), room)
    end
  end

  describe "times" do
    test "messages show a time alone with human day separators in the viewer's zone and clock",
         %{rae_conn: rae_conn, sam: sam, general: general} do
      old = message_fixture(sam, general, "old one")
      long_ago = DateTime.add(DateTime.utc_now(), -3, :day)

      Repo.update_all(where(Message, id: ^old.id),
        set: [inserted_at: long_ago]
      )

      new = message_fixture(sam, general, "new one")
      zone = "America/New_York"
      conn = put_connect_params(rae_conn, %{"time_zone" => zone, "hour_cycle" => "h12"})
      {:ok, view, _} = live(conn, ~p"/rooms/general")

      assert has_element?(
               view,
               ~s(#message-#{old.id} time[title="#{Times.full(long_ago, zone, :h12)}"]),
               Times.time(long_ago, zone, :h12)
             )

      assert has_element?(
               view,
               ~s(#message-#{new.id} time[datetime="#{Times.iso(new.inserted_at)}"]),
               Times.time(new.inserted_at, zone, :h12)
             )

      # The day separators carry human labels and full accessible names.
      old_date = Times.local_date(long_ago, zone)

      assert has_element?(
               view,
               ~s([role="separator"][aria-label="#{Times.day_full(old_date)}"]),
               Times.day(old_date, zone)
             )

      assert has_element?(view, ~s([role="separator"]), "Today")
    end

    test "a 12-hour browser sees 11:43 AM and a 24-hour browser sees 11:43",
         %{rae_conn: rae_conn, sam: sam, general: general} do
      msg = message_fixture(sam, general, "clock check")
      at = ~U[2026-12-21 16:43:35Z]
      Repo.update_all(where(Message, id: ^msg.id), set: [inserted_at: at])

      conn_12 =
        put_connect_params(rae_conn, %{
          "time_zone" => "America/New_York",
          "hour_cycle" => "h12"
        })

      {:ok, view_12, _} = live(conn_12, ~p"/rooms/general")

      assert has_element?(
               view_12,
               ~s(#message-#{msg.id} time[title="Monday, December 21, 2026 at 11:43:35 AM EST"]),
               "11:43 AM"
             )

      conn_24 =
        put_connect_params(rae_conn, %{
          "time_zone" => "America/New_York",
          "hour_cycle" => "h23"
        })

      {:ok, view_24, _} = live(conn_24, ~p"/rooms/general")

      assert has_element?(
               view_24,
               ~s(#message-#{msg.id} time[title="Monday, December 21, 2026 at 11:43:35 EST"]),
               "11:43"
             )

      refute has_element?(view_24, "#message-#{msg.id} time", "AM")
    end

    test "a bad zone falls back to UTC", %{rae_conn: rae_conn, sam: sam, general: general} do
      message = message_fixture(sam, general, "hi")
      conn = put_connect_params(rae_conn, %{"time_zone" => "Not/AZone"})
      {:ok, view, _} = live(conn, ~p"/rooms/general")
      assert has_element?(view, ~s(#message-#{message.id} time[title$=" UTC"]))
    end
  end

  describe "history" do
    test "a room with 500 messages opens with one page in a bounded number of queries",
         %{sam_conn: sam_conn, sam: sam, general: general} do
      many_messages(sam, general, 500)

      handler = "count-queries-#{inspect(self())}"
      me = self()

      :telemetry.attach(
        handler,
        [:techat, :repo, :query],
        fn _, _, _, _ -> send(me, :query) end,
        nil
      )

      {:ok, view, _} = live(sam_conn, ~p"/rooms/general")
      :telemetry.detach(handler)
      queries = count_received(:query)

      ids = message_ids(view)
      assert length(ids) == 50
      # Both renders (plain HTML, then connected) together; since M3 this
      # includes the sidebar's unread counts and the room's member list, and
      # since M8 the agents the member may ask to start and the messages'
      # work requests (one query for the page, not one per message), since
      # #64 their reactions (again one query for the page), since #93 the
      # sidebar's Agents section (one query when empty), and since #98
      # whether the member is a guest (pins, managing, adding a guest), and
      # since #92 the getting-started strip in general (three for a member).
      assert queries < 89, "opening the room ran #{queries} queries"
      assert has_element?(view, "#messages li", "Message number 500")
      refute has_element?(view, "#messages li", "Message number 450")
      refute has_element?(view, "#room-start")

      # Scrolling back loads the next page above, keeping what is there.
      render_hook(view, "load_older", %{})
      ids = message_ids(view)
      assert length(ids) == 100
      assert ids == Enum.sort(ids)
      assert has_element?(view, "#messages li", "Message number 401")

      for _ <- 1..8, do: render_hook(view, "load_older", %{})
      assert length(message_ids(view)) == 500
      assert has_element?(view, "#room-start")
    end

    test "after loading older messages the first one joins its group",
         %{sam_conn: sam_conn, sam: sam, general: general} do
      many_messages(sam, general, 60)
      {:ok, view, _} = live(sam_conn, ~p"/rooms/general")
      [first | _] = message_ids(view)
      assert has_element?(view, "#message-#{first}", "Sam Taylor")

      render_hook(view, "load_older", %{})
      refute has_element?(view, "#message-#{first}", "Sam Taylor")
    end

    defp count_received(message, count \\ 0) do
      receive do
        ^message -> count_received(message, count + 1)
      after
        0 -> count
      end
    end
  end

  describe "rooms" do
    test "browse rooms survives hand-sent events of the wrong shape", %{rae_conn: rae_conn} do
      {:ok, view, _} = live(rae_conn, ~p"/rooms")

      for {event, params} <- [
            {"join", %{}},
            {"join", %{"id" => %{"a" => 1}}},
            {"join", %{"id" => ["1"]}},
            {"leave", %{"id" => "x"}},
            {"leave", %{}},
            {"no_such_event", %{}}
          ] do
        render_hook(view, event, params)
      end

      assert Process.alive?(view.pid)
      assert has_element?(view, "#open-rooms")
    end

    test "new room survives hand-sent events of the wrong shape", %{rae_conn: rae_conn} do
      {:ok, view, _} = live(rae_conn, ~p"/rooms/new")

      render_hook(view, "validate", %{})
      render_hook(view, "validate", %{"room" => "x"})
      render_hook(view, "validate", %{"room" => ["x"]})
      render_hook(view, "create", %{"room" => "x"})

      html =
        render_hook(view, "create", %{"room" => %{"name" => %{"a" => 1}, "kind" => ["open"]}})

      assert html =~ "Enter a name."
      render_hook(view, "create", %{})
      render_hook(view, "no_such_event", %{})

      assert Process.alive?(view.pid)
      assert Repo.aggregate(Techat.Chat.Room, :count) == 1
    end

    test "a room name follows the same rule as a member's name", %{sam_conn: sam_conn} do
      {:ok, view, _} = live(sam_conn, ~p"/rooms/new")

      for {name, error} <- [
            {"ops" <> <<0x202E::utf8>> <> "evil", "Remove the invisible direction marks."},
            {"!!! ...", "Use at least one letter, digit or emoji."},
            {"\u200B\u200B", "Enter a name."}
          ] do
        html = view |> form("#new-room-form", room: %{name: name}) |> render_submit()
        assert html =~ error, name
      end

      {:error, {:live_redirect, %{to: "/rooms/ops"}}} =
        view |> form("#new-room-form", room: %{name: "\u200B ops \uFEFF"}) |> render_submit()

      assert Repo.get_by!(Techat.Chat.Room, slug: "ops").name == "ops"
    end

    test "create a private room, add a member by name; the sidebar follows live",
         %{sam_conn: sam_conn, rae_conn: rae_conn, rae: rae} do
      {:ok, rae_view, _} = live(rae_conn, ~p"/rooms/general")
      {:ok, view, _} = live(sam_conn, ~p"/rooms/new")

      {:ok, view, _} =
        view
        |> form("#new-room-form", room: %{name: "Design Crit", kind: "private"})
        |> render_submit()
        |> follow_redirect(sam_conn, ~p"/rooms/design-crit")

      assert has_element?(view, "#room-title", "Design Crit")
      assert has_element?(view, ~s(#room-list a[aria-current="page"]), "Design Crit")
      assert has_element?(view, "#room-list", "Private room:")
      refute has_element?(rae_view, "#room-list", "Design Crit")

      view |> element("#add-member-form") |> render_submit(%{"member_id" => rae.id})
      assert has_element?(rae_view, "#room-list", "Design Crit")

      view |> form("#rename-form", room: %{name: "Crit"}) |> render_submit()
      assert has_element?(rae_view, "#room-list", "Crit")
      assert has_element?(view, "#room-title", "Crit")

      view |> element("button", "Archive room") |> render_click()
      refute has_element?(rae_view, "#room-list", "Crit")
      assert has_element?(view, "#composer-closed", "archived")

      view |> element("button", "Unarchive room") |> render_click()
      assert has_element?(rae_view, "#room-list", "Crit")
      assert has_element?(view, "#composer")
    end

    test "two members creating rooms with the same name at once get two slugs",
         %{sam_conn: sam_conn, rae_conn: rae_conn} do
      {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/new")
      {:ok, rae_view, _} = live(rae_conn, ~p"/rooms/new")

      results =
        [sam_view, rae_view]
        |> Enum.map(fn view ->
          Task.async(fn ->
            view
            |> form("#new-room-form", room: %{name: "Launch", kind: "open"})
            |> render_submit()
          end)
        end)
        |> Enum.map(&Task.await/1)

      targets = for {:error, {:live_redirect, %{to: to}}} <- results, do: to
      assert Enum.sort(targets) == ["/rooms/launch", "/rooms/launch-2"]
    end

    test "browse rooms lists open rooms, never private ones, and joins",
         %{rae_conn: rae_conn, sam: sam} do
      open = room_fixture(sam, name: "Lobby")
      room_fixture(sam, name: "Hidden", kind: "private")

      {:ok, view, _} = live(rae_conn, ~p"/rooms")
      assert has_element?(view, "#open-room-#{open.id}", "Lobby")
      refute render(view) =~ "Hidden"

      view |> element("#open-room-#{open.id} button", "Join") |> render_click()
      assert has_element?(view, "#room-list", "Lobby")
      assert has_element?(view, "#open-room-#{open.id} button", "Leave")
    end

    test "a room's name is escaped in the page, the title and the sidebar",
         %{sam_conn: sam_conn, sam: sam} do
      room = room_fixture(sam, name: "<script>alert(1)</script>")
      html = sam_conn |> get(~p"/rooms/#{room.slug}") |> html_response(200)
      refute html =~ "<script>alert(1)</script>"
      assert html =~ "&lt;script&gt;alert(1)&lt;/script&gt; · techat"
    end

    test "a signed-out visitor is sent to sign in", %{conn: conn} do
      assert redirected_to(get(conn, ~p"/rooms/general")) == ~p"/sign-in"
    end

    test "pages are not stored", %{sam_conn: sam_conn} do
      conn = get(sam_conn, ~p"/rooms/general")
      assert get_resp_header(conn, "cache-control") == ["no-store"]
    end
  end

  test "preferences sync across tabs and pins across members", %{
    sam_conn: conn,
    rae_conn: other,
    general: room,
    sam: sam
  } do
    message = message_fixture(sam, room, "Start here")
    {:ok, view, _} = live(conn, ~p"/rooms/general")
    {:ok, tab, _} = live(conn, ~p"/rooms/general")
    {:ok, peer, _} = live(other, ~p"/rooms/general")
    view |> element("#room-notifications button[phx-value-level=muted]") |> render_click()

    assert has_element?(
             tab,
             "#room-notifications button[phx-value-level=muted][aria-pressed=true]"
           )

    assert has_element?(tab, "span[title=Muted]")
    refute has_element?(peer, "#room-pins")

    assert has_element?(
             view,
             ~s(button[phx-click=pin][aria-label="Pin"][title="Pin"] .hero-bookmark)
           )

    view |> element("button[phx-click=pin]") |> render_click()

    assert has_element?(
             view,
             ~s(button[phx-click=unpin][aria-label="Unpin"][title="Unpin"] .hero-bookmark-solid)
           )

    assert has_element?(
             peer,
             "#room-pins a[href='/rooms/general?at=#{message.id}']",
             "Start here"
           )

    peer |> element("#room-pins button") |> render_click()
    refute has_element?(view, "#room-pins")
  end

  test "messages render copy-link permalinks and long-post collapse controls in rooms and threads",
       %{sam_conn: conn, general: room, sam: sam} do
    parent = message_fixture(sam, room, "Check this out:\n\n```elixir\nIO.puts(:hi)\n```")

    {:ok, reply} =
      Chat.create_message(Techat.Accounts.Scope.for_member(sam), room, %{
        "body" => "Thread reply",
        "parent_id" => parent.id
      })

    {:ok, view, _} = live(conn, ~p"/rooms/general")

    assert has_element?(
             view,
             "#copy-link-#{parent.id}[data-copy-link='/rooms/general?at=#{parent.id}'][aria-label='Copy link']"
           )

    assert has_element?(
             view,
             "#message-body-wrap-#{parent.id} .message-collapse-toggle[aria-controls='message-body-#{parent.id}']"
           )

    assert has_element?(view, "#message-body-#{parent.id} pre code")

    {:ok, thread_view, _} = live(conn, ~p"/rooms/general/threads/#{parent.id}")

    assert has_element?(
             thread_view,
             "#thread-copy-link-#{parent.id}[data-copy-link='/rooms/general?at=#{parent.id}']"
           )

    assert has_element?(
             thread_view,
             "#thread-copy-link-#{reply.id}[data-copy-link='/rooms/general/threads/#{parent.id}?at=#{reply.id}']"
           )
  end
end
