defmodule TechatWeb.ProfileLiveTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Techat.Accounts

  setup :register_and_sign_in_member

  test "changes the name, and the sidebar follows", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/profile")

    view |> form("#name-form", member: %{"name" => "Renamed Person"}) |> render_submit()
    assert has_element?(view, "#signed-in-member", "Renamed Person")

    html = view |> form("#name-form", member: %{"name" => ""}) |> render_submit()
    assert html =~ "Enter a name."
  end

  test "a hand-made event with a wrong shape leaves the page alive", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/profile")

    render_hook(view, "save_name", %{"x" => "1"})
    html = render_hook(view, "save_name", %{"member" => %{"name" => %{"a" => "b"}}})
    assert html =~ "Enter a name."
    render_hook(view, "save_password", %{"password" => ["x"]})
    assert Process.alive?(view.pid)
  end

  test "a wrong current password changes nothing and says so", %{conn: conn, member: member} do
    {:ok, view, _} = live(conn, ~p"/profile")

    html =
      view
      |> form("#password-form",
        password: %{"current_password" => "wrong password!", "password" => "a brand new password"}
      )
      |> render_submit()

    assert html =~ "That is not your current password."
    assert {:ok, _} = Accounts.sign_in(member.email, valid_member_password(), "127.0.0.1")
  end

  test "a new password ends the other sessions and keeps this one", %{conn: conn, member: member} do
    other = Accounts.generate_session_token(member)
    TechatWeb.Endpoint.subscribe(Accounts.session_topic(other))
    {:ok, view, _} = live(conn, ~p"/profile")

    html =
      view
      |> form("#password-form",
        password: %{
          "current_password" => valid_member_password(),
          "password" => "a brand new password"
        }
      )
      |> render_submit()

    assert html =~ "Your other sessions have ended."
    assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}
    assert Accounts.get_member_by_session_token(other) == nil
    assert html_response(get(conn, ~p"/profile"), 200)
  end
end
