defmodule TechatWeb.PresenceTypingLiveTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Techat.Chat
  alias Techat.Accounts.Scope
  alias TechatWeb.Presence

  setup %{conn: conn} do
    owner_fixture(%{"name" => "Olive Owner"})
    sam = member_fixture(%{"name" => "Sam Taylor"})
    rae = member_fixture(%{"name" => "Rae Lee"})
    {:ok, general} = Chat.get_room(Scope.for_member(sam), "general")
    Presence.subscribe()

    %{
      sam: sam,
      rae: rae,
      general: general,
      sam_conn: sign_in_member(conn, sam),
      rae_conn: sign_in_member(Phoenix.ConnTest.build_conn(), rae)
    }
  end

  defp status(view, member) do
    view
    |> element("#room-member-#{member.id} [data-status]")
    |> render()
    |> then(&Regex.run(~r/data-status="(\w+)"/, &1, capture: :all_but_first))
    |> hd()
  end

  # Waits for the next change in who is here.
  defp await_presence_diff do
    assert_receive %Phoenix.Socket.Broadcast{event: "presence_diff"}, 1_000
  end

  # Presence diffs reach each page on their own schedule. The test traces
  # what the page receives and looks again each time a diff lands in its
  # mailbox (a render queued after it sees its effect), until the page shows
  # the expected status; no sleeping.
  defp watch(view), do: :erlang.trace(view.pid, true, [:receive])

  defp assert_status(view, member, want),
    do: await_page(view, fn -> status(view, member) == want end, "#{member.name} #{want}")

  defp await_page(view, check, what) do
    if check.() do
      :ok
    else
      pid = view.pid

      receive do
        {:trace, ^pid, :receive, %Phoenix.Socket.Broadcast{event: "presence_diff"}} ->
          await_page(view, check, what)
      after
        2_000 -> flunk("the page never showed #{what}")
      end
    end
  end

  defp await_typing_cleared(view) do
    :erlang.trace(view.pid, true, [:receive])
    wait_typing_cleared(view)
  end

  defp wait_typing_cleared(view) do
    if render(view) =~ "is typing" do
      pid = view.pid

      receive do
        {:trace, ^pid, :receive, :typing_expire} -> wait_typing_cleared(view)
      after
        2_000 -> flunk("the typing line did not clear")
      end
    else
      :ok
    end
  end

  defp stop(view) do
    ref = Process.monitor(view.pid)
    GenServer.stop(view.pid, :normal)
    assert_receive {:DOWN, ^ref, :process, _, _}
  end

  describe "who is here" do
    test "a second member shows online, then offline once they leave",
         %{sam_conn: sam_conn, rae_conn: rae_conn, sam: sam} do
      {:ok, rae_view, _} = live(rae_conn, ~p"/rooms/general")
      watch(rae_view)
      await_presence_diff()
      assert_status(rae_view, sam, "offline")

      {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/general")
      await_presence_diff()
      assert_status(rae_view, sam, "online")
      assert has_element?(rae_view, "#room-member-#{sam.id}", "Online")

      stop(sam_view)
      await_presence_diff()
      assert_status(rae_view, sam, "offline")
    end

    test "one member on two devices is one person, away only when every window is",
         %{sam_conn: sam_conn, rae_conn: rae_conn, sam: sam} do
      {:ok, rae_view, _} = live(rae_conn, ~p"/rooms/general")
      watch(rae_view)
      {:ok, phone, _} = live(sam_conn, ~p"/rooms/general")
      {:ok, laptop, _} = live(sam_conn, ~p"/profile")
      for _ <- 1..3, do: await_presence_diff()

      assert map_size(Map.filter(Presence.statuses(), fn {id, _} -> id == sam.id end)) == 1
      assert length(Presence.list(Presence.topic())[to_string(sam.id)].metas) == 2
      assert length(Regex.scan(~r/id="room-member-#{sam.id}"/, render(rae_view))) == 1

      render_hook(phone, "presence", %{"away" => true})
      await_presence_diff()
      assert_status(rae_view, sam, "online")

      render_hook(laptop, "presence", %{"away" => true})
      await_presence_diff()
      assert_status(rae_view, sam, "away")

      render_hook(laptop, "presence", %{"away" => false})
      await_presence_diff()
      assert_status(rae_view, sam, "online")

      # The away window closing leaves the active one: still online.
      stop(phone)
      await_presence_diff()
      assert_status(rae_view, sam, "online")

      stop(laptop)
      await_presence_diff()
      assert_status(rae_view, sam, "offline")
    end

    test "a direct message in the sidebar shows the other member's presence",
         %{sam_conn: sam_conn, rae_conn: rae_conn, sam: sam, rae: rae} do
      {:ok, room} = Chat.start_direct(Scope.for_member(sam), [rae.id])
      {:ok, sam_view, _} = live(sam_conn, ~p"/profile")
      watch(sam_view)
      assert has_element?(sam_view, "#direct-link-#{room.id} [data-status=offline]", "Offline")

      {:ok, _rae_view, _} = live(rae_conn, ~p"/profile")

      await_page(
        sam_view,
        fn ->
          has_element?(sam_view, "#direct-link-#{room.id} [data-status=online]", "Online")
        end,
        "Rae Lee online"
      )
    end

    test "hand-sent presence events of the wrong shape change nothing",
         %{sam_conn: sam_conn, sam: sam} do
      {:ok, view, _} = live(sam_conn, ~p"/rooms/general")

      for params <- [%{}, %{"away" => "yes"}, %{"away" => %{}}, %{"away" => [true]}, ["x"]] do
        render_hook(view, "presence", params)
      end

      assert Process.alive?(view.pid)
      assert Presence.statuses()[sam.id] == :online
    end
  end

  describe "is typing" do
    test "shows for the other client, clears when they send, and clears itself",
         %{sam_conn: sam_conn, rae_conn: rae_conn} do
      {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/general")
      {:ok, rae_view, _} = live(rae_conn, ~p"/rooms/general")

      render_hook(sam_view, "typing", %{})
      assert render(rae_view) =~ "Sam Taylor is typing"
      refute render(sam_view) =~ "is typing"

      sam_view |> form("#composer", message: %{body: "done"}) |> render_submit()
      refute render(rae_view) =~ "is typing"

      # A keypress more than once in two seconds is not sent again...
      render_hook(sam_view, "typing", %{})
      render_hook(sam_view, "typing", %{})
      assert render(rae_view) =~ "Sam Taylor is typing"

      # ...and the line clears itself a moment after the last one: each
      # time the page's own expiry timer fires, look again.
      await_typing_cleared(rae_view)
    end

    test "two and three people typing read naturally", %{} do
      assert TechatWeb.RoomLive.typing_text(%{}) == ""
      assert TechatWeb.RoomLive.typing_text(%{1 => {"Sam", 0}}) == "Sam is typing"

      assert TechatWeb.RoomLive.typing_text(%{1 => {"Sam", 0}, 2 => {"Lee", 0}}) ==
               "Lee and Sam are typing"

      assert TechatWeb.RoomLive.typing_text(%{1 => {"A", 0}, 2 => {"B", 0}, 3 => {"C", 0}}) ==
               "Several people are typing"
    end

    test "is not broadcast more than once every two seconds",
         %{sam_conn: sam_conn, general: general} do
      Techat.Chat.Events.subscribe(Techat.Chat.Events.typing_topic(general.id))
      {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/general")

      for _ <- 1..10, do: render_hook(sam_view, "typing", %{})

      assert_received {:typing, _, "Sam Taylor"}
      refute_received {:typing, _, _}
    end

    test "nothing about typing is written to the database",
         %{sam_conn: sam_conn} do
      {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/general")
      handler = "typing-writes-#{inspect(self())}"
      me = self()

      :telemetry.attach(
        handler,
        [:techat, :repo, :query],
        fn _, _, meta, _ -> send(me, {:query, meta.query}) end,
        nil
      )

      render_hook(sam_view, "typing", %{})
      :telemetry.detach(handler)
      writes = for {:query, q} <- flush(), q =~ ~r/^(INSERT|UPDATE|DELETE)/i, do: q
      assert writes == []
    end
  end

  defp flush do
    receive do
      message -> [message | flush()]
    after
      0 -> []
    end
  end
end
