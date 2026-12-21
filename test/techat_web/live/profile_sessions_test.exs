defmodule TechatWeb.ProfileSessionsTest do
  @moduledoc "Signed-in devices on the profile: the list, signing one out, and the rest."
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest
  import Ecto.Query, only: [from: 2]

  alias Techat.{Accounts, FakePush, Push, Repo}
  alias Techat.Accounts.{MemberToken, Scope}

  @iphone "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1"
  @chrome_mac "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

  setup :register_and_sign_in_member

  setup do
    previous = Application.get_env(:techat, Techat.Push)
    Application.put_env(:techat, Techat.Push, enabled: true, allow_loopback: true)
    on_exit(fn -> Application.put_env(:techat, Techat.Push, previous) end)
    %{push: FakePush.start()}
  end

  defp current_token(conn), do: Plug.Conn.get_session(conn, :member_token)

  defp session_id(token),
    do: Repo.one(from(t in MemberToken, where: t.token == ^token, select: t.id))

  test "lists each session, this one first and marked, with no Sign out on it",
       %{conn: conn, member: member} do
    phone = Accounts.generate_session_token(member, @iphone)
    {:ok, view, _} = live(conn, ~p"/profile")

    this = session_id(current_token(conn))
    other = session_id(phone)

    assert has_element?(view, "#session-#{this}", "This device")
    refute has_element?(view, "#session-#{this} button")
    assert has_element?(view, "#session-#{other}", "Safari on iPhone")
    refute has_element?(view, "#session-#{other}", "This device")
    assert has_element?(view, "#session-#{other} button", "Sign out")
    assert has_element?(view, "#session-#{other}", "Signed in")
    assert has_element?(view, "#session-#{other}", "Last active")
    assert has_element?(view, "#sign-out-others", "Sign out everywhere else")
  end

  test "this device comes first, even when another was active more recently",
       %{conn: conn, member: member} do
    phone = Accounts.generate_session_token(member, @iphone)
    this = current_token(conn)

    Repo.update_all(from(t in MemberToken, where: t.token == ^this),
      set: [last_active_at: DateTime.add(DateTime.utc_now(:second), -120, :second)]
    )

    Repo.update_all(from(t in MemberToken, where: t.token == ^phone),
      set: [last_active_at: DateTime.utc_now(:second)]
    )

    {:ok, view, _} = live(conn, ~p"/profile")

    ids =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#sessions > li")
      |> LazyHTML.attribute("id")

    assert ids == ["session-#{session_id(this)}", "session-#{session_id(phone)}"]
  end

  test "a session from before user agents were kept shows its device after its next page load",
       %{conn: conn} do
    this = current_token(conn)

    Repo.update_all(from(t in MemberToken, where: t.token == ^this),
      set: [user_agent: nil, last_active_at: nil]
    )

    conn = conn |> Plug.Conn.put_req_header("user-agent", @chrome_mac) |> get(~p"/profile")
    assert html_response(conn, 200) =~ "Chrome on macOS"

    assert Repo.one(from(t in MemberToken, where: t.token == ^this, select: t.user_agent)) ==
             @chrome_mac

    # Kept, not replaced, by a later request from another browser.
    get(recycle(conn) |> Plug.Conn.put_req_header("user-agent", @iphone), ~p"/profile")

    assert Repo.one(from(t in MemberToken, where: t.token == ^this, select: t.user_agent)) ==
             @chrome_mac
  end

  test "says which session gets notifications", %{conn: conn, member: member, push: push} do
    phone = Accounts.generate_session_token(member, @iphone)
    browser = FakePush.browser()

    {:ok, _} =
      Push.subscribe(
        Scope.for_member(member),
        FakePush.subscription_params(browser, push.url <> "/push/1"),
        phone
      )

    {:ok, view, _} = live(conn, ~p"/profile")
    assert has_element?(view, "#session-#{session_id(phone)}", "Gets notifications")
    refute has_element?(view, "#session-#{session_id(current_token(conn))}", "Gets notifications")
  end

  test "Sign out ends that session, its device and its pages; this one stays",
       %{conn: conn, member: member, push: push} do
    phone = Accounts.generate_session_token(member, @iphone)
    browser = FakePush.browser()
    scope = Scope.for_member(member)

    {:ok, device} =
      Push.subscribe(scope, FakePush.subscription_params(browser, push.url <> "/p/2"), phone)

    TechatWeb.Endpoint.subscribe(Accounts.session_topic(phone))
    id = session_id(phone)
    {:ok, view, _} = live(conn, ~p"/profile")

    view |> element("#session-#{id} button") |> render_click()

    assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}
    assert Accounts.get_member_by_session_token(phone) == nil
    assert Push.get_device(scope, device.id) == {:error, :not_found}
    refute has_element?(view, "#session-#{id}")
    refute has_element?(view, "#sign-out-others")
    assert render(view) =~ "That device is signed out."
    assert html_response(get(conn, ~p"/profile"), 200)
  end

  test "Sign out everywhere else ends every other session", %{conn: conn, member: member} do
    phone = Accounts.generate_session_token(member, @iphone)
    laptop = Accounts.generate_session_token(member, @chrome_mac)
    TechatWeb.Endpoint.subscribe(Accounts.session_topic(laptop))
    {:ok, view, _} = live(conn, ~p"/profile")

    view |> element("#sign-out-others") |> render_click()

    assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}
    assert Accounts.get_member_by_session_token(phone) == nil
    assert Accounts.get_member_by_session_token(laptop) == nil
    assert Accounts.get_member_by_session_token(current_token(conn))
    assert has_element?(view, "#session-#{session_id(current_token(conn))}")
    refute has_element?(view, "#sign-out-others")
  end

  test "a hand-sent sign out of this session or someone else's changes nothing",
       %{conn: conn} do
    stranger = member_fixture(%{"name" => "Stranger"})
    theirs = Accounts.generate_session_token(stranger, @iphone)
    {:ok, view, _} = live(conn, ~p"/profile")

    render_hook(view, "sign_out_session", %{"id" => session_id(current_token(conn))})
    render_hook(view, "sign_out_session", %{"id" => to_string(session_id(theirs))})
    render_hook(view, "sign_out_session", %{"id" => "nope"})
    render_hook(view, "sign_out_session", %{"id" => %{"a" => 1}})
    render_hook(view, "sign_out_session", %{})

    assert Process.alive?(view.pid)
    assert Accounts.get_member_by_session_token(current_token(conn))
    assert Accounts.get_member_by_session_token(theirs)
  end
end
