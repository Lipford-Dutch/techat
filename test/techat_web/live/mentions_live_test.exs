defmodule TechatWeb.MentionsLiveTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Techat.Chat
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
      rae_conn: sign_in_member(conn, rae)
    }
  end

  defp scope(member), do: Scope.for_member(member)

  test "a new mention arrives at the top, live, marked New", %{
    sam: sam,
    rae_conn: rae_conn,
    general: general
  } do
    older = message_fixture(sam, general, "@Rae Lee first")
    {:ok, view, _} = live(rae_conn, ~p"/mentions")
    assert has_element?(view, "#mention-#{older.id} .mention-new", "New")

    newer = message_fixture(sam, general, "@Rae Lee second")
    assert has_element?(view, "#mention-#{newer.id}", "second")
    assert has_element?(view, "#mention-#{newer.id} .mention-new", "New")
    html = render(view)

    assert :binary.match(html, "mention-#{newer.id}") < :binary.match(html, "mention-#{older.id}")

    # A message that mentions someone else never shows here.
    other = message_fixture(sam, general, "nobody here")
    refute has_element?(view, "#mention-#{other.id}")
  end

  test "a mention already read is not New; one past the read mark is", %{
    sam: sam,
    rae: rae,
    rae_conn: rae_conn,
    general: general
  } do
    read = message_fixture(sam, general, "@Rae Lee old news")
    :ok = Chat.mark_read(scope(rae), general, read.id)
    unread = message_fixture(sam, general, "@Rae Lee fresh")

    {:ok, view, _} = live(rae_conn, ~p"/mentions")
    refute has_element?(view, "#mention-#{read.id} .mention-new")
    assert has_element?(view, "#mention-#{unread.id} .mention-new")
  end

  test "Mark all read clears New and brings the sidebar's count to zero", %{
    sam: sam,
    rae: rae,
    rae_conn: rae_conn,
    general: general
  } do
    side = room_fixture(sam, name: "Side")
    {:ok, _} = Chat.join_room(scope(rae), side.id)
    a = message_fixture(sam, general, "@Rae Lee one")
    b = message_fixture(sam, side, "@Rae Lee two")
    parent = message_fixture(sam, general, "a thread")

    {:ok, reply} =
      Chat.create_message(scope(sam), general, %{
        "body" => "@Rae Lee in a reply",
        "parent_id" => to_string(parent.id)
      })

    {:ok, view, _} = live(rae_conn, ~p"/mentions")
    assert has_element?(view, "#mentions-count", "3")
    assert has_element?(view, "#mark-all-read")

    assert has_element?(
             view,
             ~s(#mark-all-read[title="Marks each room read up to its newest mention."])
           )

    view |> element("#mark-all-read") |> render_click()

    for m <- [a, b, reply], do: refute(has_element?(view, "#mention-#{m.id} .mention-new"))
    refute has_element?(view, "#mark-all-read")
    refute has_element?(view, "#mentions-count")
    assert Enum.all?(Chat.unread_counts(scope(rae)), fn {_, c} -> c.mentions == 0 end)
  end

  test "a mention in a direct message's thread is read in its thread", %{
    sam: sam,
    rae: rae,
    rae_conn: rae_conn
  } do
    {:ok, room} = Chat.start_direct(scope(sam), [rae.id])
    parent = message_fixture(sam, room, "a thought")
    :ok = Chat.mark_read(scope(rae), room, parent.id)

    {:ok, reply} =
      Chat.create_message(scope(sam), room, %{"body" => "@Rae Lee look", "parent_id" => parent.id})

    {:ok, view, _} = live(rae_conn, ~p"/mentions")
    assert has_element?(view, "#mention-#{reply.id} .mention-new")
    assert has_element?(view, "#mentions-count", "1")

    view |> element("#mark-all-read") |> render_click()
    refute has_element?(view, "#mention-#{reply.id} .mention-new")
    refute has_element?(view, "#mentions-count")
    assert Chat.unread_counts(scope(rae)) == %{}
  end

  test "opening one marks that one read", %{
    sam: sam,
    rae: rae,
    rae_conn: rae_conn,
    general: general
  } do
    side = room_fixture(sam, name: "Side")
    {:ok, _} = Chat.join_room(scope(rae), side.id)
    a = message_fixture(sam, general, "@Rae Lee one")
    b = message_fixture(sam, side, "@Rae Lee two")

    {:ok, view, _} = live(rae_conn, ~p"/mentions")
    assert has_element?(view, "#mentions-count", "2")

    # The link carries the event and goes on to the room (the browser
    # follows `navigate` after sending it).
    link = element(view, "#mention-#{a.id} a", "Open in")
    assert render(link) =~ ~s(href="/rooms/general?at=#{a.id}")
    render_click(link)
    refute has_element?(view, "#mention-#{a.id} .mention-new")
    assert has_element?(view, "#mentions-count", "1")

    assert Chat.unread_mention_ids(scope(rae), [a.id, b.id]) == MapSet.new([b.id])
    assert Chat.unread_counts(scope(rae))[general.id] == nil
  end

  test "hand-sent events change nothing they may not", %{
    sam: sam,
    rae: rae,
    rae_conn: rae_conn,
    general: general
  } do
    private = room_fixture(sam, name: "Secret", kind: "private")
    hidden = message_fixture(sam, private, "only Sam")
    mine = message_fixture(sam, general, "@Rae Lee mine")
    {:ok, view, _} = live(rae_conn, ~p"/mentions")

    for params <- [%{}, %{"id" => "x"}, %{"id" => %{}}, %{"id" => hidden.id}] do
      render_hook(view, "open", params)
    end

    # None of those was an unread mention of Rae's, so nothing was read.
    assert Chat.unread_mention_ids(scope(rae), [mine.id]) == MapSet.new([mine.id])
    assert Chat.unread_counts(scope(rae))[private.id] == nil

    render_hook(view, "mark_all_read", %{"junk" => [1]})
    assert Process.alive?(view.pid)
    assert Chat.unread_mention_ids(scope(rae), [mine.id]) == MapSet.new()
  end

  test "a long body uses the rooms' collapse", %{sam: sam, rae_conn: rae_conn, general: general} do
    message = message_fixture(sam, general, "@Rae Lee " <> String.duplicate("line\n\n", 60))
    {:ok, view, _} = live(rae_conn, ~p"/mentions")
    assert has_element?(view, "#mention-#{message.id} [phx-hook$='MessageBody']")
    assert has_element?(view, "#mention-#{message.id} .message-collapse-toggle", "Show more")
  end
end
