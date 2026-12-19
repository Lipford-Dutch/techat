defmodule TechatWeb.QuickSwitcherTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Techat.Chat
  alias Techat.Accounts.Scope

  setup %{conn: conn} do
    _owner = owner_fixture(%{"name" => "Olive Owner"})
    sam = member_fixture(%{"name" => "Sam Taylor"})
    rae = member_fixture(%{"name" => "Rae Lee"})
    kit = member_fixture(%{"name" => "Kit Moss"})

    %{
      sam: sam,
      rae: rae,
      kit: kit,
      sam_conn: sign_in_member(conn, sam),
      rae_conn: sign_in_member(Phoenix.ConnTest.build_conn(), rae)
    }
  end

  defp scope(member), do: Scope.for_member(member)

  test "lists the member's rooms and direct messages with the shortcut and the sidebar button",
       %{sam_conn: sam_conn, sam: sam, rae: rae} do
    ops = room_fixture(sam, name: "Ops", kind: "private")
    {:ok, direct} = Chat.start_direct(scope(sam), [rae.id])

    {:ok, view, _} = live(sam_conn, ~p"/rooms/general")

    assert has_element?(view, "#quick-switcher-open", "Jump to…")
    assert has_element?(view, ~s(#quick-switcher-open[aria-keyshortcuts="Control+K Meta+K"]))
    assert has_element?(view, ~s(dialog#quick-switcher[phx-hook]))
    assert has_element?(view, ~s(#quick-switcher-q[role="combobox"]))

    {:ok, general} = Chat.get_room(scope(sam), "general")

    assert has_element?(
             view,
             ~s(#switch-#{general.id}[role="option"][data-name="general"]),
             "here"
           )

    assert has_element?(
             view,
             ~s(#switch-#{ops.id}[href="/rooms/#{ops.slug}"][data-name="ops"]),
             "Private room:"
           )

    assert has_element?(
             view,
             ~s(#switch-#{direct.id}[data-kind="direct"][data-name="rae lee"]),
             "Direct message:"
           )
  end

  test "never lists a private room or direct message the member is not in",
       %{rae_conn: rae_conn, sam: sam, rae: rae, kit: kit} do
    secret = room_fixture(sam, name: "Secret plans", kind: "private")
    {:ok, theirs} = Chat.start_direct(scope(sam), [kit.id])
    open = room_fixture(sam, name: "Not joined")

    {:ok, view, html} = live(rae_conn, ~p"/rooms/general")

    refute has_element?(view, "#switch-#{secret.id}")
    refute has_element?(view, "#switch-#{theirs.id}")
    refute html =~ "Secret plans"
    refute html =~ "secret plans"
    # Rooms the member has not joined stay in Browse rooms.
    refute has_element?(view, "#switch-#{open.id}")

    {:ok, _} = Chat.add_member(scope(sam), secret.id, rae.id)
    assert has_element?(view, "#switch-#{secret.id}", "Secret plans")
  end

  test "shows unread counts and follows a room's link",
       %{rae_conn: rae_conn, sam: sam, rae: rae} do
    room = room_fixture(sam, name: "Builds")
    {:ok, view, _} = live(rae_conn, ~p"/rooms/general")
    refute has_element?(view, "#switch-#{room.id}")

    {:ok, _} = Chat.join_room(scope(rae), room.id)
    # The page follows the new room's activity once it has heard of it.
    assert has_element?(view, "#switch-#{room.id}", "Builds")
    message_fixture(sam, room, "Build is green")

    assert has_element?(view, "#switch-#{room.id}", "1")

    {:ok, room_view, _} =
      view |> element("#switch-#{room.id}") |> render_click() |> follow_redirect(rae_conn)

    assert has_element?(room_view, "#messages", "Build is green")
  end

  test "is on every signed-in page, not only rooms", %{sam_conn: sam_conn} do
    {:ok, view, _} = live(sam_conn, ~p"/mentions")
    assert has_element?(view, "dialog#quick-switcher")
    assert has_element?(view, "#quick-switcher-open")
  end
end
