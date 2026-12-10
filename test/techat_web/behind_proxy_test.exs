defmodule TechatWeb.BehindProxyTest do
  # Production settings behind a proxy or tunnel that ends HTTPS: Secure
  # cookies, HSTS, the page's Content-Security-Policy, and that the proxy's
  # word counts only from a trusted address. Changes app env, so not async.
  use TechatWeb.ConnCase, async: false

  alias TechatWeb.RemoteIp

  setup do
    on_exit(fn ->
      RemoteIp.configure("")
      Application.delete_env(:techat, :secure_cookies)
      Application.delete_env(:techat, :hsts)
    end)
  end

  defp page(peer, headers \\ []) do
    conn = build_conn() |> Map.put(:remote_ip, peer)
    conn = Enum.reduce(headers, conn, fn {k, v}, c -> put_req_header(c, k, v) end)
    get(conn, "/setup")
  end

  defp session_cookie(conn) do
    conn
    |> get_resp_header("set-cookie")
    |> Enum.find(&String.starts_with?(&1, "_techat_key="))
  end

  test "from a trusted proxy saying https: the request is https, the cookie Secure, no redirect" do
    RemoteIp.configure("10.0.0.1")

    conn =
      page({10, 0, 0, 1}, [{"x-forwarded-proto", "https"}, {"x-forwarded-for", "203.0.113.9"}])

    assert conn.status == 200
    assert conn.scheme == :https
    assert conn.remote_ip == {203, 0, 113, 9}
    cookie = session_cookie(conn)
    assert cookie =~ "; secure"
    assert cookie =~ "; HttpOnly"
    assert cookie =~ "; SameSite=Lax"
  end

  test "a trusted IPv4 proxy is trusted when it arrives IPv4-mapped, as on a `::` socket" do
    RemoteIp.configure("10.47.53.0/24,127.0.0.1")

    conn =
      page({0, 0, 0, 0, 0, 0xFFFF, 0x0A2F, 0x3502}, [
        {"x-forwarded-proto", "https"},
        {"x-forwarded-for", "203.0.113.9"}
      ])

    assert conn.remote_ip == {203, 0, 113, 9}
    assert session_cookie(conn) =~ "; secure"
  end

  test "from an untrusted peer the forwarded headers are ignored" do
    RemoteIp.configure("10.0.0.1")

    conn =
      page({10, 0, 0, 2}, [{"x-forwarded-proto", "https"}, {"x-forwarded-for", "203.0.113.9"}])

    assert conn.status == 200
    assert conn.scheme == :http
    assert conn.remote_ip == {10, 0, 0, 2}
    refute session_cookie(conn) =~ "; secure"
  end

  test "plain http from a trusted proxy is served, never redirected" do
    RemoteIp.configure("10.0.0.1")
    conn = page({10, 0, 0, 1}, [{"x-forwarded-proto", "http"}])
    assert conn.status == 200
    assert get_resp_header(conn, "location") == []
  end

  test "when the public address is https the cookie is Secure and HSTS is sent" do
    Application.put_env(:techat, :secure_cookies, true)
    Application.put_env(:techat, :hsts, true)
    conn = page({127, 0, 0, 1})

    assert session_cookie(conn) =~ "; secure"
    assert get_resp_header(conn, "strict-transport-security") == ["max-age=31536000"]
    # Every response, not only pages.
    assert get_resp_header(get(build_conn(), "/healthz"), "strict-transport-security") != []
  end

  test "with an http public address there is no HSTS and the cookie is not Secure" do
    conn = page({127, 0, 0, 1})
    assert get_resp_header(conn, "strict-transport-security") == []
    refute session_cookie(conn) =~ "; secure"
  end

  test "pages allow scripts, styles and connections to their own origin only" do
    conn = page({127, 0, 0, 1})
    [policy] = get_resp_header(conn, "content-security-policy")

    assert policy =~ "default-src 'self'"
    assert policy =~ "script-src 'self';"
    assert policy =~ "style-src 'self';"
    assert policy =~ "connect-src 'self' ws://localhost:* wss://localhost:*"
    assert policy =~ "frame-ancestors 'none'"
    refute policy =~ "unsafe"

    # So the page itself holds no inline script.
    html = html_response(conn, 200)
    assert Regex.scan(~r/<script(?![^>]*\ssrc=)[^>]*>/, html) == []
  end
end
