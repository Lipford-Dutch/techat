defmodule TechatWeb.UnreadMentionsLiveTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest
  import Ecto.Query, only: [from: 2]

  alias Techat.{Chat, Repo}
  alias Techat.Chat.Room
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

  defp send_message(view, body) do
    view |> form("#composer", message: %{body: body}) |> render_submit()
  end

  defp stop_view(view) do
    ref = Process.monitor(view.pid)
    GenServer.stop(view.pid, :normal)
    assert_receive {:DOWN, ^ref, :process, _, _}
  end

  defp collect_viewer_queries do
    receive do
      {:viewer_query, pid, q} -> [{pid, q} | collect_viewer_queries()]
    after
      0 -> []
    end
  end

  defp count_queries(fun) do
    handler = "count-queries-#{inspect(self())}"
    me = self()

    :telemetry.attach(
      handler,
      [:techat, :repo, :query],
      fn _, _, _, _ -> send(me, :query) end,
      nil
    )

    result = fun.()
    :telemetry.detach(handler)
    {result, count_received(0)}
  end

  defp count_received(n) do
    receive do
      :query -> count_received(n + 1)
    after
      0 -> n
    end
  end

  describe "unread counts" do
    test "rise for a member not viewing the room, clear when they view it, never count your own",
         %{sam_conn: sam_conn, rae_conn: rae_conn, general: general, rae: rae} do
      {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/general")
      {:ok, rae_view, _} = live(rae_conn, ~p"/profile")
      refute has_element?(rae_view, "#unread-#{general.id}")

      send_message(sam_view, "one")
      send_message(sam_view, "two")

      assert has_element?(rae_view, "#unread-#{general.id}", "2")
      assert has_element?(rae_view, "#room-link-#{general.id} a.font-semibold")
      assert page_title(rae_view) =~ "(2) "
      # Sam reads his own messages as read, and they never count.
      refute has_element?(sam_view, "#unread-#{general.id}")
      refute page_title(sam_view) =~ "("

      {:ok, rae_room, _} = live(rae_conn, ~p"/rooms/general")
      refute has_element?(rae_room, "#unread-#{general.id}")
      assert Chat.unread_counts(scope(rae)) == %{}
      # Rae's other page hears that the room was read, title and all.
      refute has_element?(rae_view, "#unread-#{general.id}")
      assert page_title(rae_view) == "Profile"
    end

    test "a room open in a window without focus counts, and reads on focus",
         %{sam_conn: sam_conn, rae_conn: rae_conn, general: general, rae: rae} do
      {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/general")
      {:ok, rae_view, _} = live(rae_conn, ~p"/rooms/general")

      render_hook(rae_view, "window_focus", %{"focused" => false})
      send_message(sam_view, "while you were away")
      assert has_element?(rae_view, "#unread-#{general.id}", "1")

      render_hook(rae_view, "window_focus", %{"focused" => true})
      refute has_element?(rae_view, "#unread-#{general.id}")

      # With focus, a new message is read as it arrives; the page writes it
      # when the window loses focus (or on its timer, or when it closes).
      send_message(sam_view, "seen at once")
      refute has_element?(rae_view, "#unread-#{general.id}")
      render_hook(rae_view, "window_focus", %{"focused" => false})
      assert Chat.unread_counts(scope(rae)) == %{}
    end

    test "100 messages to 10 focused viewers cost each a bounded number of writes, all end read",
         %{sam: sam, general: general} do
      viewers =
        for n <- 1..10 do
          member = member_fixture(%{"name" => "Viewer #{n}"})
          conn = sign_in_member(Phoenix.ConnTest.build_conn(), member)
          {:ok, view, _} = live(conn, ~p"/rooms/general")
          {member, view}
        end

      pids = MapSet.new(viewers, fn {_, view} -> view.pid end)
      me = self()
      handler = "viewer-queries-#{inspect(self())}"

      :telemetry.attach(
        handler,
        [:techat, :repo, :query],
        fn _, _, meta, _ ->
          if MapSet.member?(pids, self()), do: send(me, {:viewer_query, self(), meta.query})
        end,
        nil
      )

      messages = for n <- 1..100, do: message_fixture(sam, general, "number #{n}")

      # One viewer goes away halfway through a second run of messages.
      {_, leaver} = hd(viewers)
      halfway = for n <- 1..50, do: message_fixture(sam, general, "more #{n}")
      stop_view(leaver)
      rest = for n <- 51..60, do: message_fixture(sam, general, "more #{n}")

      # The others go away at the end; each writes once as it closes.
      for {_, view} <- tl(viewers), do: stop_view(view)
      :telemetry.detach(handler)

      queries = collect_viewer_queries()

      for {_, view} <- viewers do
        mine = for {pid, q} <- queries, pid == view.pid, do: q
        writes = Enum.count(mine, &(&1 =~ ~r/^UPDATE "memberships"/))
        assert writes <= 2, "a viewer wrote its marker #{writes} times"
        assert length(mine) <= 4, "a viewer ran #{length(mine)} queries for 160 messages"
      end

      [{leaver_member, _} | others] = viewers
      assert Chat.last_read_id(scope(leaver_member), general) == List.last(halfway).id

      for {member, _} <- others,
          do: assert(Chat.last_read_id(scope(member), general) == List.last(rest).id)

      _ = messages
    end

    test "a focused page writes its marker on its timer and when it loses focus",
         %{sam: sam, rae: rae, rae_conn: rae_conn, general: general} do
      {:ok, view, _} = live(rae_conn, ~p"/rooms/general")
      first = message_fixture(sam, general, "one")
      render(view)
      assert Chat.last_read_id(scope(rae), general) != first.id

      send(view.pid, :flush_read)
      render(view)
      assert Chat.last_read_id(scope(rae), general) == first.id

      second = message_fixture(sam, general, "two")
      render_hook(view, "window_focus", %{"focused" => false})
      assert Chat.last_read_id(scope(rae), general) == second.id
    end

    test "the New line stays where it was after a reconnect",
         %{rae_conn: rae_conn, sam: sam, rae: rae, general: general} do
      read = message_fixture(sam, general, "already read")
      :ok = Chat.mark_read(scope(rae), general, read.id)
      first_new = message_fixture(sam, general, "first new")

      {:ok, view, _} = live(rae_conn, ~p"/rooms/general")
      assert has_element?(view, "#message-#{first_new.id} #new-line")
      assert has_element?(view, "#message-scroller[data-last-read='#{read.id}']")
      stop_view(view)
      assert Chat.last_read_id(scope(rae), general) == first_new.id

      # The page comes back saying the marker it was shown.
      conn = put_connect_params(rae_conn, %{"last_read_id" => to_string(read.id)})
      {:ok, view, _} = live(conn, ~p"/rooms/general")
      assert has_element?(view, "#message-#{first_new.id} #new-line")

      # A marker from another room, or junk, is ignored for the member's own.
      other = room_fixture(sam, name: "Elsewhere")
      elsewhere = message_fixture(sam, other, "x")

      for bad <- [to_string(elsewhere.id), "abc", "-1", %{"a" => 1}] do
        conn = put_connect_params(rae_conn, %{"last_read_id" => bad})
        {:ok, view, _} = live(conn, ~p"/rooms/general")
        refute has_element?(view, "#new-line")
      end
    end

    test "a message that mentions you is tinted, one that you write mentioning yourself is not",
         %{sam_conn: sam_conn, rae_conn: rae_conn} do
      {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/general")
      {:ok, rae_view, _} = live(rae_conn, ~p"/rooms/general")
      send_message(sam_view, "for @Rae Lee")
      send_message(sam_view, "for @Sam Taylor")
      [for_rae, for_sam] = Repo.all(from(m in Techat.Chat.Message, order_by: m.id))

      assert has_element?(rae_view, "#message-#{for_rae.id} .message-group--mention")
      refute has_element?(sam_view, "#message-#{for_sam.id} .message-group--mention")
      refute has_element?(sam_view, "#message-#{for_sam.id} .mention")
      refute has_element?(sam_view, "#mentions-count")
    end

    test "past 50 mentions in one message the sender is told",
         %{sam_conn: sam_conn, rae_conn: rae_conn} do
      {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/general")
      _ = rae_conn
      html = send_message(sam_view, String.duplicate("@Rae Lee ", 51))
      assert html =~ "Only the first 50 mentions in a message count"
    end

    test "completion lists active members only; a big room asks the server by prefix",
         %{sam: sam, sam_conn: sam_conn, rae: rae, general: general} do
      gone = member_fixture(%{"name" => "Gone Member"})

      Repo.update_all(from(m in Techat.Accounts.Member, where: m.id == ^gone.id),
        set: [deactivated_at: DateTime.utc_now(:second)]
      )

      {:ok, view, _} = live(sam_conn, ~p"/rooms/general")
      refute has_element?(view, "#room-member-#{gone.id}")
      refute view |> element("#composer-body") |> render() =~ "Gone Member"
      assert has_element?(view, "#composer-body[data-search='false']")

      for n <- 1..55, do: member_fixture(%{"name" => "Crowd #{n}"})
      {:ok, view, _} = live(sam_conn, ~p"/rooms/general")
      assert has_element?(view, "#composer-body[data-search='true'][data-members='[]']")

      render_hook(view, "mention_search", %{"q" => "rae"})
      assert_reply(view, %{members: [%{id: id, name: "Rae Lee"}]})
      assert id == rae.id

      render_hook(view, "mention_search", %{"q" => "Crowd 1"})
      assert_reply(view, %{members: members})
      assert length(members) == 8

      # A malformed search changes nothing and answers nothing.
      for params <- [%{}, %{"q" => %{}}, %{"q" => [1]}],
          do: render_hook(view, "mention_search", params)

      assert Process.alive?(view.pid)
      _ = {sam, general}
    end

    test "opening a room shows the New line above the first unread message",
         %{rae_conn: rae_conn, sam: sam, rae: rae, general: general} do
      read = message_fixture(sam, general, "already read")
      :ok = Chat.mark_read(scope(rae), general, read.id)
      message_fixture(rae, general, "my own")
      first_new = message_fixture(sam, general, "first new")
      message_fixture(sam, general, "second new")

      {:ok, view, _} = live(rae_conn, ~p"/rooms/general")
      assert has_element?(view, "#message-#{first_new.id} #new-line", "New")
      assert length(Regex.scan(~r/id="new-line"/, render(view))) == 1
    end

    test "a member in 50 rooms gets the sidebar counts in a bounded number of queries",
         %{sam: sam, rae: rae, rae_conn: rae_conn} do
      rooms = for n <- 1..50, do: room_fixture(sam, name: "Room #{n}")

      for room <- rooms do
        {:ok, _} = Chat.join_room(scope(rae), room.id)
        message_fixture(sam, room, "unread in #{room.name}")
      end

      {{:ok, view, _}, queries_50} = count_queries(fn -> live(rae_conn, ~p"/profile") end)
      assert has_element?(view, "#unread-#{hd(rooms).id}", "1")

      other = member_fixture(%{"name" => "Few Rooms"})
      for room <- Enum.take(rooms, 2), do: {:ok, _} = Chat.join_room(scope(other), room.id)
      conn = sign_in_member(Phoenix.ConnTest.build_conn(), other)
      {{:ok, _view, _}, queries_2} = count_queries(fn -> live(conn, ~p"/profile") end)

      assert queries_50 == queries_2, "50 rooms ran #{queries_50} queries, 2 rooms #{queries_2}"
      assert queries_50 < 40
    end

    test "a new message updates the counts without a database read on other pages",
         %{sam_conn: sam_conn, rae_conn: rae_conn, general: general} do
      {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/general")
      {:ok, rae_view, _} = live(rae_conn, ~p"/profile")
      render(rae_view)

      {_, _} = count_queries(fn -> send_message(sam_view, "hello") end)

      handler = "rae-queries"
      me = self()
      rae_pid = rae_view.pid

      :telemetry.attach(
        handler,
        [:techat, :repo, :query],
        fn _, _, _, _ -> if self() == rae_pid, do: send(me, :rae_query) end,
        nil
      )

      send_message(sam_view, "again")
      assert has_element?(rae_view, "#unread-#{general.id}", "2")
      :telemetry.detach(handler)
      refute_received :rae_query
    end

    test "a page marks a message read once, however often focus is sent",
         %{rae_conn: rae_conn, sam: sam, general: general} do
      message_fixture(sam, general, "hello")
      {:ok, view, _} = live(rae_conn, ~p"/rooms/general")

      {_, queries} =
        count_queries(fn ->
          for _ <- 1..50, do: render_hook(view, "window_focus", %{"focused" => true})
        end)

      assert queries == 0
    end

    test "hand-sent focus and typing events of the wrong shape leave the room alive",
         %{rae_conn: rae_conn} do
      {:ok, view, _} = live(rae_conn, ~p"/rooms/general")

      for params <- [%{}, %{"focused" => "no"}, %{"focused" => %{}}, %{"focused" => [1]}] do
        render_hook(view, "window_focus", params)
      end

      render_hook(view, "typing", %{"anything" => %{"deep" => [1]}})
      assert Process.alive?(view.pid)
      assert has_element?(view, "#composer")
    end
  end

  describe "mentions" do
    test "a mention reaches the mentions page and the count, tinted, with the composer's list",
         %{sam_conn: sam_conn, rae_conn: rae_conn, rae: rae, sam: sam} do
      {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/general")
      {:ok, rae_view, _} = live(rae_conn, ~p"/profile")

      # The composer offers the room's members (not yourself) after "@".
      composer = sam_view |> element("#composer-body") |> render()
      assert composer =~ ~s(aria-autocomplete="list")
      assert composer =~ "Rae Lee"
      refute composer =~ "Sam Taylor"

      send_message(sam_view, "Look @Rae Lee")
      assert has_element?(rae_view, "#mentions-count", "1")
      assert has_element?(sam_view, "#messages .mention", "@Rae Lee")
      refute has_element?(sam_view, "#messages .message-group--mention")

      {:ok, mentions, _} = live(rae_conn, ~p"/mentions")
      [message] = Repo.all(Techat.Chat.Message)
      assert has_element?(mentions, "#mention-#{message.id}", "Look")
      assert has_element?(mentions, "#mention-#{message.id}", "Sam Taylor")

      assert has_element?(
               mentions,
               ~s(#mention-#{message.id} a[href="/rooms/general?at=#{message.id}"])
             )

      {:ok, room_view, _} = live(rae_conn, ~p"/rooms/general?at=#{message.id}")
      assert has_element?(room_view, "#message-scroller[data-focus='#{message.id}']")
      assert has_element?(room_view, "#message-#{message.id} .message-group--mention")
      # Read now, so the mention no longer counts.
      refute has_element?(room_view, "#mentions-count")
      _ = {rae, sam}
    end

    test "a mention of someone not in the room mentions nobody", %{sam: sam, rae_conn: rae_conn} do
      room = room_fixture(sam, name: "Quiet", kind: "private")
      message_fixture(sam, room, "@Rae Lee hello")
      {:ok, view, _} = live(rae_conn, ~p"/mentions")
      assert has_element?(view, "#no-mentions")
      refute has_element?(view, "#mentions-count")
    end

    test "the mentions page never shows a room the member has left or was removed from",
         %{sam: sam, rae: rae, rae_conn: rae_conn} do
      room = room_fixture(sam, name: "Side")
      {:ok, _} = Chat.join_room(scope(rae), room.id)
      message = message_fixture(sam, room, "@Rae Lee in side")
      {:ok, view, _} = live(rae_conn, ~p"/mentions")
      assert has_element?(view, "#mention-#{message.id}")

      {:ok, _} = Chat.leave_room(scope(rae), room.id)
      {:ok, view, _} = live(rae_conn, ~p"/mentions")
      refute has_element?(view, "#mention-#{message.id}")

      # A removed membership (here, deleted outright) is the same.
      private = room_fixture(sam, name: "Private", kind: "private")
      {:ok, _} = Chat.add_member(scope(sam), private.id, rae.id)
      secret = message_fixture(sam, private, "@Rae Lee secret")

      Repo.delete_all(
        from(m in Techat.Chat.Membership,
          where: m.room_id == ^private.id and m.member_id == ^rae.id
        )
      )

      {:ok, view, _} = live(rae_conn, ~p"/mentions")
      refute has_element?(view, "#mention-#{secret.id}")
    end

    test "the mentions page pages, and survives hand-sent events", %{
      sam: sam,
      rae_conn: rae_conn,
      general: general
    } do
      for n <- 1..55, do: message_fixture(sam, general, "@Rae Lee number #{n}")
      {:ok, view, _} = live(rae_conn, ~p"/mentions")
      assert length(Regex.scan(~r/id="mention-\d+"/, render(view))) == 50
      assert has_element?(view, "#mentions li", "number 55")
      refute has_element?(view, "#mentions li", "number 5\n")

      view |> element("#load-older-mentions") |> render_click()
      assert length(Regex.scan(~r/id="mention-\d+"/, render(view))) == 55
      refute has_element?(view, "#load-older-mentions")

      # Asking for more with none left, or with junk, changes nothing.
      render_hook(view, "load_older", %{"x" => %{}})
      render_hook(view, "nope", ["list"])
      assert length(Regex.scan(~r/id="mention-\d+"/, render(view))) == 55
    end

    test "signed out, the mentions page goes to sign in", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/sign-in"}}} = live(conn, ~p"/mentions")
    end
  end

  describe "with threads" do
    setup %{sam: sam, general: general} do
      %{parent: message_fixture(sam, general, "a thread starts here")}
    end

    defp reply(member, room, parent, body, also \\ false) do
      {:ok, reply} =
        Chat.create_message(scope(member), room, %{
          "body" => body,
          "parent_id" => to_string(parent.id),
          "also_in_room" => to_string(also)
        })

      reply
    end

    test "a mention in a reply counts, links to the thread, and makes the member follow it",
         %{sam: sam, rae: rae, rae_conn: rae_conn, general: general, parent: parent} do
      {:ok, rae_view, _} = live(rae_conn, ~p"/profile")
      :ok = Chat.mark_read(scope(rae), general, parent.id)
      reply = reply(sam, general, parent, "over to @Rae Lee")

      assert Chat.following?(scope(rae), parent)
      assert Chat.unread_counts(scope(rae))[general.id] == %{messages: 1, mentions: 1}
      assert has_element?(rae_view, "#mentions-count", "1")

      {:ok, mentions, _} = live(rae_conn, ~p"/mentions")

      assert has_element?(
               mentions,
               ~s(#mention-#{reply.id} a[href="/rooms/general/threads/#{parent.id}"])
             )
    end

    test "an edit that adds a mention to a reply makes the member follow",
         %{sam: sam, rae: rae, general: general, parent: parent} do
      reply = reply(sam, general, parent, "no one yet")
      refute Chat.following?(scope(rae), parent)
      {:ok, _} = Chat.update_message(scope(sam), reply.id, %{"body" => "now @Rae Lee"})
      assert Chat.following?(scope(rae), parent)
    end

    test "a reply only in its thread does not raise the room's unread count; one sent to the room does",
         %{sam: sam, rae: rae, rae_conn: rae_conn, general: general, parent: parent} do
      :ok = Chat.mark_read(scope(rae), general, parent.id)
      {:ok, rae_view, _} = live(rae_conn, ~p"/profile")

      reply(sam, general, parent, "only in the thread")
      refute has_element?(rae_view, "#unread-#{general.id}")
      assert Chat.unread_counts(scope(rae)) == %{}

      reply(sam, general, parent, "in the room too", true)
      assert has_element?(rae_view, "#unread-#{general.id}", "1")
      assert Chat.unread_counts(scope(rae))[general.id] == %{messages: 1, mentions: 0}
    end

    test "the reply box offers mentions and says when you type",
         %{sam_conn: sam_conn, rae_conn: rae_conn, parent: parent} do
      {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/general/threads/#{parent.id}")
      {:ok, rae_view, _} = live(rae_conn, ~p"/rooms/general")

      box = sam_view |> element("#thread-composer-body") |> render()
      assert box =~ ~s(data-typing="true")
      assert box =~ ~s(data-mention-box="thread-mention-box")
      assert box =~ "Rae Lee"

      render_hook(sam_view, "typing", %{})
      assert render(rae_view) =~ "Sam Taylor is typing"
    end
  end

  describe "direct messages" do
    test "starting one with the same person twice, even at once, opens one conversation",
         %{sam_conn: sam_conn, rae_conn: rae_conn, sam: sam, rae: rae} do
      {:ok, sam_view, _} = live(sam_conn, ~p"/direct/new")
      {:ok, rae_view, _} = live(rae_conn, ~p"/direct/new")

      results =
        [{sam_view, rae.id}, {rae_view, sam.id}]
        |> Enum.map(fn {view, other} ->
          Task.async(fn ->
            view
            |> form("#new-direct-form", %{"member_ids" => [to_string(other)]})
            |> render_submit()
          end)
        end)
        |> Enum.map(&Task.await/1)

      targets = for {:error, {:live_redirect, %{to: to}}} <- results, do: to
      assert [same, same] = targets
      assert Repo.aggregate(from(r in Room, where: r.kind == "direct"), :count) == 1

      # And again later, the same one.
      {:ok, sam_view, _} = live(sam_conn, ~p"/direct/new")

      assert {:error, {:live_redirect, %{to: ^same}}} =
               sam_view
               |> form("#new-direct-form", %{"member_ids" => [to_string(rae.id)]})
               |> render_submit()
    end

    test "it shows the other members' names, sits in its own sidebar section and has no settings",
         %{sam_conn: sam_conn, sam: sam, rae: rae} do
      {:ok, room} = Chat.start_direct(scope(sam), [rae.id])
      {:ok, view, _} = live(sam_conn, ~p"/rooms/#{room.slug}")

      assert has_element?(view, "#room-title", "Rae Lee")
      assert page_title(view) =~ "Rae Lee"
      assert has_element?(view, "#direct-link-#{room.id}", "Rae Lee")
      refute has_element?(view, "#room-link-#{room.id}")
      refute has_element?(view, "#room-settings")
      assert has_element?(view, "#composer-body[placeholder='Message Rae Lee']")
    end

    test "every direct message counts for the other member, live",
         %{sam_conn: sam_conn, rae_conn: rae_conn, sam: sam, rae: rae} do
      {:ok, room} = Chat.start_direct(scope(sam), [rae.id])
      {:ok, rae_view, _} = live(rae_conn, ~p"/profile")
      assert has_element?(rae_view, "#direct-link-#{room.id}")

      {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/#{room.slug}")
      send_message(sam_view, "psst")
      assert has_element?(rae_view, "#direct-link-#{room.id}", "1")
    end

    test "a new direct message appears in the other member's sidebar",
         %{sam_conn: sam_conn, rae_conn: rae_conn, rae: rae} do
      {:ok, rae_view, _} = live(rae_conn, ~p"/profile")
      {:ok, sam_view, _} = live(sam_conn, ~p"/direct/new")

      {:error, {:live_redirect, %{to: "/rooms/" <> slug}}} =
        sam_view
        |> form("#new-direct-form", %{"member_ids" => [to_string(rae.id)]})
        |> render_submit()

      room = Repo.get_by!(Room, slug: slug)
      assert has_element?(rae_view, "#direct-link-#{room.id}", "Sam Taylor")
    end

    test "a ninth member is refused and says why", %{sam_conn: sam_conn} do
      others = for n <- 1..8, do: member_fixture(%{"name" => "Person #{n}"})
      {:ok, view, _} = live(sam_conn, ~p"/direct/new")

      html =
        view
        |> form("#new-direct-form", %{"member_ids" => Enum.map(others, &to_string(&1.id))})
        |> render_submit()

      assert html =~ "up to 8 people, you included"
      assert Repo.aggregate(from(r in Room, where: r.kind == "direct"), :count) == 0
    end

    test "the picker survives hand-sent events of the wrong shape", %{sam_conn: sam_conn} do
      {:ok, view, _} = live(sam_conn, ~p"/direct/new")

      for params <- [
            %{},
            %{"member_ids" => "1"},
            %{"member_ids" => [%{}]},
            %{"member_ids" => ["\0"]}
          ] do
        render_hook(view, "start", params)
      end

      assert render(view) =~ "Choose at least one person." or render(view) =~ "cannot be added"
      assert Process.alive?(view.pid)
    end

    test "a third person cannot read it by URL, event or topic",
         %{sam: sam, rae: rae} do
      third = member_fixture(%{"name" => "Third"})
      third_conn = sign_in_member(Phoenix.ConnTest.build_conn(), third)
      {:ok, room} = Chat.start_direct(scope(sam), [rae.id])
      message = message_fixture(sam, room, "between us")

      assert_error_sent(404, fn -> get(third_conn, ~p"/rooms/#{room.slug}") end)
      assert_raise TechatWeb.NotFoundError, fn -> live(third_conn, ~p"/rooms/#{room.slug}") end

      {:ok, view, _} = live(third_conn, ~p"/rooms/general")
      render_hook(view, "edit", %{"id" => to_string(message.id)})
      render_hook(view, "delete", %{"id" => to_string(message.id)})
      render_hook(view, "cancel_edit", %{"id" => to_string(message.id)})
      refute render(view) =~ "between us"
      assert Repo.get!(Techat.Chat.Message, message.id).body == "between us"
      refute has_element?(view, "#direct-link-#{room.id}")

      assert {:error, :not_found} = Chat.subscribe_room(scope(third), room)
      assert Chat.subscribe_activity(scope(third), [room.id]) == []
    end
  end
end
