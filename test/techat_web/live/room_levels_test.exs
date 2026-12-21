defmodule TechatWeb.RoomLevelsTest do
  @moduledoc """
  A room's notification level on screen: the bell's choices and its name,
  the sidebar's mark beside a room not on Default, the note on the
  Notifications page, and the unread total the app badge reads.
  """
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Techat.Chat
  alias Techat.Accounts.Scope

  setup %{conn: conn} do
    _owner = owner_fixture(%{"name" => "Olive Owner"})
    sam = member_fixture(%{"name" => "Sam Taylor"})
    rae = member_fixture(%{"name" => "Rae Lee"})
    {:ok, general} = Chat.get_room(Scope.for_member(sam), "general")
    %{sam: sam, rae: rae, general: general, conn: sign_in_member(conn, sam)}
  end

  test "the bell offers four levels, each with what it does, and names the current one",
       %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/rooms/general")

    assert has_element?(
             view,
             ~s(#room-notifications summary[aria-label="Room notifications: Default"])
           )

    for {level, words} <- [
          {"everything", "Notify me about every message here."},
          {"all", "Notify me about mentions and questions. Show everything as unread."},
          {"mentions", "Only mentions count as unread. A question to you still notifies."},
          {"muted", "Nothing, except a question to you or the result of work you asked for."}
        ] do
      assert has_element?(view, "#notification-level-#{level}", words)
    end

    assert has_element?(view, "#notification-level-all[aria-pressed=true]")

    view |> element("#notification-level-everything") |> render_click()

    assert has_element?(
             view,
             ~s(#room-notifications summary[aria-label="Room notifications: Every message"] .hero-bell-alert-mini)
           )

    assert has_element?(view, "#notification-level-everything[aria-pressed=true]")
    assert has_element?(view, "#notification-level-all[aria-pressed=false]")
  end

  test "a direct message has no Every message choice", %{conn: conn, sam: sam, rae: rae} do
    {:ok, dm} = Chat.start_direct(Scope.for_member(sam), [rae.id])
    {:ok, view, _} = live(conn, ~p"/rooms/#{dm.slug}")

    refute has_element?(view, "#notification-level-everything")

    for {level, words} <- [
          {"all", "Notify me about every message."},
          {"mentions", "Only mentions count as unread and notify."},
          {"muted", "Nothing, except a question to you or the result of work you asked for."}
        ] do
      assert has_element?(view, "#notification-level-#{level}", words)
    end

    refute render(view) =~ "Notify me about mentions and questions"

    # Sent by hand anyway, it is refused and the page lives on.
    render_hook(view, "notification_level", %{"level" => "everything"})
    assert Chat.notification_levels(Scope.for_member(sam))[dm.id] == nil
    render_hook(view, "notification_level", %{"level" => %{"x" => 1}})
    render_hook(view, "notification_level", %{})
    assert Process.alive?(view.pid)
  end

  test "the sidebar marks a room on any level but Default, with its words",
       %{conn: conn, sam: sam, general: general} do
    {:ok, view, _} = live(conn, ~p"/threads")
    refute has_element?(view, "#room-list .level-indicator")

    for {level, icon, words} <- [
          {"everything", "hero-bell-alert-mini", "Every message"},
          {"mentions", "hero-at-symbol-mini", "Mentions only"},
          {"muted", "hero-bell-slash-mini", "Muted"}
        ] do
      {:ok, _} = Chat.set_notification_level(Scope.for_member(sam), general, level)
      mark = ~s(.level-indicator[data-level="#{level}"][title="#{words}"])
      assert has_element?(view, "#{mark} .#{icon}")
      assert has_element?(view, "#{mark} .sr-only", words)
    end

    {:ok, _} = Chat.set_notification_level(Scope.for_member(sam), general, "all")
    refute has_element?(view, ".level-indicator")
  end

  test "the page carries the unread total for the app badge",
       %{conn: conn, rae: rae, general: general} do
    {:ok, view, _} = live(conn, ~p"/threads")
    assert has_element?(view, ~s(#app-badge[phx-hook=AppBadge][data-count="0"]))

    {:ok, _} = Chat.create_message(Scope.for_member(rae), general, %{"body" => "One"})
    {:ok, _} = Chat.create_message(Scope.for_member(rae), general, %{"body" => "Two"})
    assert has_element?(view, ~s(#app-badge[data-count="2"]))
  end

  test "the Notifications page says where the room levels are", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/settings/notifications")

    assert has_element?(
             view,
             "#room-levels-note",
             "Each room has its own level: open the bell at the top of a room."
           )
  end
end
