defmodule Techat.Accounts.SessionsTest do
  @moduledoc "What a session keeps for the profile's signed-in devices."
  use TechatWeb.ConnCase

  import Ecto.Query, only: [from: 2]

  alias Techat.{Accounts, Repo}
  alias Techat.Accounts.{MemberToken, Scope}

  defp record(token), do: Repo.one(from(t in MemberToken, where: t.token == ^token))

  test "a device's name in plain words, from its user agent" do
    for {ua, name} <- [
          {"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
           "Chrome on macOS"},
          {"Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1",
           "Safari on iPhone"},
          {"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Safari/605.1.15",
           "Safari on macOS"},
          {"Mozilla/5.0 (Android 15; Mobile; rv:133.0) Gecko/133.0 Firefox/133.0",
           "Firefox on Android"},
          {"Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 Edg/131.0.0.0",
           "Edge on Windows"},
          {"Mozilla/5.0 (X11; Linux x86_64; rv:133.0) Gecko/20100101 Firefox/133.0",
           "Firefox on Linux"},
          {"Mozilla/5.0 (iPad; CPU OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/131.0 Mobile/15E148 Safari/604.1",
           "Chrome on iPad"},
          # The desktop app's webview on a Mac names no browser.
          {"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko)",
           "techat desktop app"},
          {"curl/8.7.1", "A browser"},
          {"", "A browser"},
          {nil, "A browser"}
        ] do
      assert MemberToken.device_name(ua) == name, "#{inspect(ua)} should read #{name}"
    end
  end

  test "a session keeps the user agent it signed in with, cut to 200 characters" do
    member = member_fixture()
    long = "Mozilla/5.0 " <> String.duplicate("x", 400) <> "\n"
    token = Accounts.generate_session_token(member, long)
    assert String.length(record(token).user_agent) == 200
    refute record(token).user_agent =~ "\n"

    assert record(Accounts.generate_session_token(member, <<0xFF, 0xFE>>)).user_agent == nil
    assert record(Accounts.generate_session_token(member)).user_agent == nil
  end

  test "last active is written at most once every five minutes" do
    member = member_fixture()
    token = Accounts.generate_session_token(member)
    {_member, session} = Accounts.get_member_by_session_token(token)
    started = session.last_active_at
    assert started

    a_minute_ago = DateTime.add(started, -60, :second)

    Repo.update_all(from(t in MemberToken, where: t.token == ^token),
      set: [last_active_at: a_minute_ago]
    )

    {_member, session} = Accounts.get_member_by_session_token(token)
    Accounts.note_session_active(session)
    assert record(token).last_active_at == a_minute_ago

    long_ago = DateTime.add(started, -6 * 60, :second)

    Repo.update_all(from(t in MemberToken, where: t.token == ^token),
      set: [last_active_at: long_ago]
    )

    {_member, session} = Accounts.get_member_by_session_token(token)
    Accounts.note_session_active(session)
    assert DateTime.compare(record(token).last_active_at, long_ago) == :gt
  end

  test "a request notes the session active, and signing in records the browser",
       %{conn: conn} do
    owner_fixture()
    member = member_fixture(%{"email" => "lee@example.com"})
    ua = "Mozilla/5.0 (Android 15; Mobile; rv:133.0) Gecko/133.0 Firefox/133.0"

    conn =
      conn
      |> Plug.Conn.put_req_header("user-agent", ua)
      |> post(~p"/sign-in", %{
        "member" => %{"email" => "lee@example.com", "password" => valid_member_password()}
      })

    token = get_session(conn, :member_token)
    assert record(token).user_agent == ua

    long_ago = DateTime.add(DateTime.utc_now(:second), -3600, :second)

    Repo.update_all(from(t in MemberToken, where: t.token == ^token),
      set: [last_active_at: long_ago]
    )

    get(recycle(conn), ~p"/profile")
    assert DateTime.compare(record(token).last_active_at, long_ago) == :gt

    [session] = Accounts.list_sessions(Scope.for_member(member), token)
    assert session.current?
    assert session.user_agent == ua
    refute session.notifications?
  end

  test "sessions are listed the one in use first, then newest activity first, only the member's own" do
    member = member_fixture()
    other = member_fixture()
    old = Accounts.generate_session_token(member, "old")
    _new = Accounts.generate_session_token(member, "new")
    current = Accounts.generate_session_token(member, "current")
    _theirs = Accounts.generate_session_token(other, "theirs")
    now = DateTime.utc_now(:second)

    for {token, ago} <- [{old, 3600}, {current, 7200}] do
      Repo.update_all(from(t in MemberToken, where: t.token == ^token),
        set: [last_active_at: DateTime.add(now, -ago, :second)]
      )
    end

    assert [
             %{user_agent: "current", current?: true},
             %{user_agent: "new", current?: false},
             %{user_agent: "old", current?: false}
           ] = Accounts.list_sessions(Scope.for_member(member), current)
  end
end
