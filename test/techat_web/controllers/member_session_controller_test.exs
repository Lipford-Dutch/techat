defmodule TechatWeb.MemberSessionControllerTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  @invalid "That email and password do not match. Check both and try again."

  setup do
    owner_fixture()
    %{member: member_fixture(%{"email" => "sam@example.com"})}
  end

  defp sign_in(conn, email, password) do
    post(conn, ~p"/sign-in", %{"member" => %{"email" => email, "password" => password}})
  end

  test "a signed-out visit to a signed-in page goes to sign-in", %{conn: conn} do
    assert redirected_to(get(conn, ~p"/")) == "/sign-in"
    assert {:error, {:redirect, %{to: "/sign-in"}}} = live(conn, ~p"/profile")
  end

  test "signs in with email and password and lands where they were going", %{conn: conn} do
    conn = get(conn, ~p"/profile")
    conn = sign_in(recycle(conn), "SAM@example.com", valid_member_password())

    assert redirected_to(conn) == "/profile"
    assert get_session(conn, :member_token)
    assert html_response(get(recycle(conn), ~p"/profile"), 200) =~ "Signs in as sam@example.com"
  end

  test "the session cookie is HttpOnly and SameSite=Lax", %{conn: conn} do
    conn = sign_in(conn, "sam@example.com", valid_member_password())

    cookie =
      conn |> get_resp_header("set-cookie") |> Enum.find(&String.starts_with?(&1, "_techat_key="))

    assert cookie =~ "HttpOnly"
    assert cookie =~ "SameSite=Lax"
    assert cookie =~ "max-age=2592000"
  end

  test "a wrong password and an unknown email give one message", %{conn: conn} do
    wrong_password = sign_in(conn, "sam@example.com", "not the password")
    unknown_email = sign_in(conn, "nobody@example.com", "not the password")

    for conn <- [wrong_password, unknown_email] do
      assert redirected_to(conn) == "/sign-in"
      assert Phoenix.Flash.get(conn.assigns.flash, :refusal) == @invalid
      refute get_session(conn, :member_token)
    end
  end

  test "the sign-in page keeps the typed email after a failure", %{conn: conn} do
    conn = sign_in(conn, "sam@example.com", "not the password")
    {:ok, _view, html} = live(recycle(conn), ~p"/sign-in")

    assert html =~ @invalid
    assert html =~ ~s(value="sam@example.com")
  end

  test "sign-in is rate limited", %{conn: conn} do
    for _ <- 1..10, do: sign_in(conn, "sam@example.com", "not the password")
    conn = sign_in(conn, "sam@example.com", valid_member_password())

    assert Phoenix.Flash.get(conn.assigns.flash, :refusal) =~ "Too many sign-in attempts"
    refute get_session(conn, :member_token)
  end

  test "a deactivated account with the right password gets the generic message",
       %{conn: conn, member: member} do
    owner = Techat.Repo.get_by!(Techat.Accounts.Member, role: "owner")

    {:ok, _} =
      Techat.Accounts.Admin.deactivate_member(Techat.Accounts.Scope.for_member(owner), member.id)

    conn = sign_in(conn, "sam@example.com", valid_member_password())
    assert Phoenix.Flash.get(conn.assigns.flash, :refusal) == @invalid
  end

  test "behind a trusted proxy, limits use the forwarded client address", %{conn: conn} do
    TechatWeb.RemoteIp.configure("127.0.0.1")
    on_exit(fn -> TechatWeb.RemoteIp.configure("") end)

    attacker = put_req_header(conn, "x-forwarded-for", "203.0.113.66")
    for _ <- 1..11, do: sign_in(attacker, "sam@example.com", "not the password")

    member =
      conn
      |> put_req_header("x-forwarded-for", "198.51.100.7")
      |> sign_in("sam@example.com", valid_member_password())

    assert redirected_to(member) == "/"
  end

  test "malformed sign-in input answers 400, never 500", %{conn: conn} do
    assert_error_sent 400, fn -> post(conn, ~p"/sign-in", %{}) end
    assert_error_sent 400, fn -> post(conn, ~p"/sign-in", %{"member" => "x"}) end

    assert_error_sent 400, fn ->
      post(conn, ~p"/sign-in", %{"member" => %{"email" => ["a"], "password" => "b"}})
    end

    conn = sign_in(conn, "sam\0@example.com", "x")
    assert redirected_to(conn) == "/sign-in"
  end

  test "signing out ends the session and its LiveViews", %{conn: conn, member: member} do
    conn = sign_in_member(conn, member)
    token = get_session(conn, :member_token)
    TechatWeb.Endpoint.subscribe(Techat.Accounts.session_topic(token))

    conn = delete(conn, ~p"/sign-out")

    assert redirected_to(conn) == "/sign-in"
    refute get_session(conn, :member_token)
    assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}
    assert Techat.Accounts.get_member_by_session_token(token) == nil
  end

  test "signing out removes this browser's push device, and only this member's",
       %{conn: conn, member: member} do
    previous = Application.get_env(:techat, Techat.Push)
    Application.put_env(:techat, Techat.Push, Keyword.merge(previous || [], allow_loopback: true))
    on_exit(fn -> Application.put_env(:techat, Techat.Push, previous) end)

    other = member_fixture()
    endpoint = "http://127.0.0.1:9/push/old-browser"

    subscribe = fn who, endpoint, session ->
      params = Techat.FakePush.subscription_params(Techat.FakePush.browser(), endpoint)

      {:ok, device} =
        Techat.Push.subscribe(Techat.Accounts.Scope.for_member(who), params, session)

      device
    end

    conn = sign_in_member(conn, member)
    token = get_session(conn, :member_token)
    # One turned on in this session, one saved before devices had a session,
    # one on another browser of the same person, and someone else's.
    this_session = subscribe.(member, "http://127.0.0.1:9/push/this-session", token)
    legacy = subscribe.(member, endpoint, nil)
    elsewhere = subscribe.(member, "http://127.0.0.1:9/push/elsewhere", nil)
    theirs = subscribe.(other, "http://127.0.0.1:9/push/theirs", nil)

    conn = delete(conn, ~p"/sign-out", %{"endpoint" => endpoint})
    assert redirected_to(conn) == "/sign-in"

    gone? = &(Techat.Repo.get(Techat.Push.Subscription, &1.id) == nil)
    assert gone?.(this_session)
    assert gone?.(legacy)
    refute gone?.(elsewhere)
    refute gone?.(theirs)

    # Someone else's endpoint sent with a sign-out removes nothing.
    conn = sign_in_member(build_conn(), member)
    delete(conn, ~p"/sign-out", %{"endpoint" => "http://127.0.0.1:9/push/theirs"})
    refute gone?.(theirs)
  end

  test "signed-in pages are never cached", %{conn: conn, member: member} do
    conn = conn |> sign_in_member(member) |> get(~p"/")
    assert get_resp_header(conn, "cache-control") == ["no-store"]
  end

  test "no route offers sign-up without an invite" do
    paths = for route <- TechatWeb.Router.__routes__(), do: route.path

    refute Enum.any?(paths, &(&1 =~ ~r/regist|sign-?up|join/))
    assert "/invite" in paths
  end
end
