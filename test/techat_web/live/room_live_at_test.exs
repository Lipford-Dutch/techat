defmodule TechatWeb.RoomLiveAtTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest
  import Ecto.Query, only: [from: 2]

  alias Techat.{Chat, Repo}
  alias Techat.Chat.Message

  setup %{conn: conn} do
    owner_fixture()
    sam = member_fixture(%{"name" => "Sam Taylor"})
    room = room_fixture(sam, %{name: "Plans"})
    # More than a catch-up holds (500), so an old message needs the page around it.
    many_messages(sam, room, 700)
    ids = Repo.all(from(m in Message, where: m.room_id == ^room.id, order_by: m.id, select: m.id))

    %{sam: sam, room: room, ids: ids, conn: sign_in_member(conn, sam)}
  end

  defp shown_ids(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#messages > li")
    |> LazyHTML.attribute("data-message-id")
    |> Enum.map(&String.to_integer/1)
  end

  test "opens the page of history around the message, which the page marks", %{
    conn: conn,
    room: room,
    ids: ids
  } do
    target = Enum.at(ids, 99)
    {:ok, view, html} = live(conn, ~p"/rooms/#{room.slug}?#{[at: target]}")

    shown = shown_ids(view)
    assert target in shown
    assert shown == Enum.slice(ids, 75..124)
    assert html =~ ~s(data-focus="#{target}")
    assert has_element?(view, "#room-not-latest", "These are older messages.")
    refute has_element?(view, "#room-start")
    assert has_element?(view, "#message-#{target}")
  end

  test "a message not far from the newest opens the usual page up to the newest", %{
    conn: conn,
    room: room,
    ids: ids
  } do
    target = Enum.at(ids, 400)
    {:ok, view, html} = live(conn, ~p"/rooms/#{room.slug}?#{[at: target]}")

    assert target in shown_ids(view)
    assert List.last(shown_ids(view)) == List.last(ids)
    assert html =~ ~s(data-focus="#{target}")
    refute has_element?(view, "#room-not-latest")
  end

  test "near the start there is no older page, near the end no notice", %{
    conn: conn,
    room: room,
    ids: ids
  } do
    {:ok, view, _} = live(conn, ~p"/rooms/#{room.slug}?#{[at: Enum.at(ids, 3)]}")
    assert has_element?(view, "#room-start")
    assert has_element?(view, "#room-not-latest")

    {:ok, view, _} = live(conn, ~p"/rooms/#{room.slug}?#{[at: List.last(ids)]}")
    assert List.last(shown_ids(view)) == List.last(ids)
    refute has_element?(view, "#room-not-latest")
  end

  test "a new message is not added after a gap, and loading newer ones reaches the end", %{
    conn: conn,
    room: room,
    ids: ids,
    sam: sam
  } do
    {:ok, view, _} = live(conn, ~p"/rooms/#{room.slug}?#{[at: Enum.at(ids, 20)]}")
    fresh = message_fixture(sam, room, "brand new")
    refute fresh.id in shown_ids(view)

    # A click brings up to 500; the banner goes when the end is reached.
    for _ <- 1..3, has_element?(view, "#room-not-latest") do
      view |> element("#room-not-latest button", "Load newer messages") |> render_click()
    end

    assert List.last(shown_ids(view)) == fresh.id
    assert Enum.slice(ids, 21..-1//1) -- shown_ids(view) == []
    refute has_element?(view, "#room-not-latest")

    # Following again: the next one arrives as usual.
    later = message_fixture(sam, room, "and one more")
    assert later.id in shown_ids(view)
  end

  test "sending from an older view opens the room at its latest", %{
    conn: conn,
    room: room,
    ids: ids
  } do
    {:ok, view, _} = live(conn, ~p"/rooms/#{room.slug}?#{[at: Enum.at(ids, 10)]}")

    view |> form("#composer", message: %{body: "hello from here"}) |> render_submit()

    assert_redirect(view, ~p"/rooms/#{room.slug}")
  end

  test "an address that names no message in this room opens the newest page", %{
    conn: conn,
    room: room,
    sam: sam,
    ids: ids
  } do
    elsewhere = message_fixture(sam, room_fixture(sam, %{name: "Elsewhere"}), "not here")

    for at <- ["abc", "0", "-5", "99999999999999999999", "1.5", to_string(elsewhere.id)] do
      {:ok, view, html} = live(conn, ~p"/rooms/#{room.slug}?#{[at: at]}")
      assert List.last(shown_ids(view)) == List.last(ids), at
      refute html =~ "data-focus=\"", at
      refute has_element?(view, "#room-not-latest")
    end

    assert get(conn, "/rooms/#{room.slug}?at[]=1").status == 200
  end

  test "a message in a private room is not opened by someone outside it", %{sam: sam} do
    private = room_fixture(sam, %{kind: "private", name: "Secret"})
    message = message_fixture(sam, private, "classified")
    rae = member_fixture()

    assert_raise TechatWeb.NotFoundError, fn ->
      live(
        sign_in_member(Phoenix.ConnTest.build_conn(), rae),
        ~p"/rooms/#{private.slug}?#{[at: message.id]}"
      )
    end
  end

  test "a removed message's neighbours are still reachable around it", %{
    conn: conn,
    room: room,
    sam: sam
  } do
    first = message_fixture(sam, room, "first")
    {:ok, _} = Chat.delete_message(Techat.Accounts.Scope.for_member(sam), first.id)

    {:ok, view, _} = live(conn, ~p"/rooms/#{room.slug}?#{[at: first.id]}")
    assert has_element?(view, "#message-#{first.id}", "This message was removed.")
  end
end
