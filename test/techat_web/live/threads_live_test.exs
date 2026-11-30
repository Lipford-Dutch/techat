defmodule TechatWeb.ThreadsLiveTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Techat.Chat
  alias Techat.Accounts.Scope

  setup %{conn: conn} do
    _owner = owner_fixture()
    sam = member_fixture(%{"name" => "Sam Taylor"})
    rae = member_fixture(%{"name" => "Rae Lee"})
    {:ok, general} = Chat.get_room(Scope.for_member(sam), "general")
    %{sam: sam, rae: rae, general: general, conn: sign_in_member(conn, sam)}
  end

  defp reply(member, room, parent, body \\ "A reply") do
    {:ok, reply} =
      Chat.create_message(Scope.for_member(member), room, %{
        "body" => body,
        "parent_id" => parent.id
      })

    reply
  end

  test "lists followed threads, unread first, and the sidebar counts them",
       %{conn: conn, sam: sam, rae: rae, general: general} do
    read = message_fixture(sam, general, "Read one")
    reply(sam, general, read)
    unread = message_fixture(sam, general, "Unread one")
    reply(rae, general, unread)

    {:ok, view, _} = live(conn, ~p"/threads")
    assert has_element?(view, "#threads-unread", "1")

    ids =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#threads > li")
      |> LazyHTML.attribute("id")

    assert ids == ["thread-#{unread.id}", "thread-#{read.id}"]
    assert has_element?(view, "#thread-#{unread.id}", "Unread replies")
    refute has_element?(view, "#thread-#{read.id}", "Unread replies")

    assert has_element?(
             view,
             ~s(#thread-#{unread.id} a[href="/rooms/general/threads/#{unread.id}"])
           )
  end

  test "a new reply updates the list live; stopping following removes it",
       %{conn: conn, sam: sam, rae: rae, general: general} do
    parent = message_fixture(sam, general, "Live one")
    reply(sam, general, parent)
    {:ok, view, _} = live(conn, ~p"/threads")
    refute has_element?(view, "#thread-#{parent.id}", "Unread replies")

    reply(rae, general, parent)
    assert has_element?(view, "#thread-#{parent.id}", "Unread replies")
    assert has_element?(view, "#threads-unread", "1")

    view |> element("#thread-#{parent.id} button", "Stop following") |> render_click()
    refute has_element?(view, "#thread-#{parent.id}")
    refute has_element?(view, "#threads-unread")
    assert has_element?(view, "#threads-empty")
  end

  test "a removed parent is listed as removed", %{conn: conn, sam: sam, general: general} do
    parent = message_fixture(sam, general, "<b>gone</b>")
    reply(sam, general, parent)
    {:ok, _} = Chat.delete_message(Scope.for_member(sam), parent.id)

    {:ok, view, _} = live(conn, ~p"/threads")
    assert has_element?(view, "#thread-#{parent.id}", "This message was removed.")
  end

  test "user text is escaped", %{conn: conn, sam: sam, general: general} do
    parent = message_fixture(sam, general, "<script>alert(1)</script>")
    reply(sam, general, parent)
    {:ok, _view, html} = live(conn, ~p"/threads")
    refute html =~ "<script>alert(1)"
    assert html =~ "&lt;script&gt;"
  end

  test "pages through many threads", %{conn: conn, sam: sam, general: general} do
    for _ <- 1..(Techat.Chat.Threads.threads_page_size() + 1) do
      reply(sam, general, message_fixture(sam, general))
    end

    {:ok, view, _} = live(conn, ~p"/threads")
    assert has_element?(view, "a", "Next page")
    render_patch(view, ~p"/threads?page=2")
    assert has_element?(view, "a", "Previous page")
    render_patch(view, ~p"/threads?page=abc")
    assert has_element?(view, "a", "Next page")
  end

  test "a page parameter of the wrong shape answers the first page, here and on Browse rooms",
       %{conn: conn} do
    for path <- [
          "/threads?page[]=1",
          "/threads?page[a]=2",
          "/threads?page=-1",
          "/threads?page=99999999",
          "/rooms?page[]=1",
          "/rooms?page=1e3"
        ] do
      assert html_response(get(conn, path), 200)
    end
  end

  test "a thread in an archived room is marked archived; one in a room left is gone",
       %{conn: conn, sam: sam, rae: rae} do
    archived = room_fixture(sam, name: "Old")
    a = message_fixture(sam, archived)
    reply(sam, archived, a)
    {:ok, _} = Chat.archive_room(Scope.for_member(sam), archived.id)

    left = room_fixture(rae, name: "Left")
    {:ok, _} = Chat.join_room(Scope.for_member(sam), left.id)
    b = message_fixture(sam, left)
    reply(rae, left, b)
    {:ok, _} = Chat.leave_room(Scope.for_member(sam), left.id)

    {:ok, view, _} = live(conn, ~p"/threads")
    assert has_element?(view, "#thread-#{a.id}", "archived")
    refute has_element?(view, "#thread-#{a.id}", "Unread replies")
    refute has_element?(view, "#thread-#{b.id}")
    refute has_element?(view, "#threads-unread")
  end

  test "malformed events change nothing", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/threads")

    for {event, params} <- [
          {"unfollow", %{"id" => %{"a" => 1}}},
          {"unfollow", %{}},
          {"unfollow", %{"id" => "abc"}},
          {"other", %{}}
        ] do
      render_hook(view, event, params)
    end

    assert render(view) =~ "Threads"
  end

  test "is not stored and needs a signed-in member", %{conn: conn} do
    conn = get(conn, ~p"/threads")
    assert html_response(conn, 200) =~ "Threads"
    assert get_resp_header(conn, "cache-control") |> hd() =~ "no-store"

    assert {:error, {:redirect, %{to: "/sign-in"}}} =
             live(Phoenix.ConnTest.build_conn(), ~p"/threads")
  end
end
