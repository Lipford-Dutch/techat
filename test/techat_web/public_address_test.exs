defmodule TechatWeb.PublicAddressTest do
  # Every absolute link techat writes comes from its configured public
  # address (PHX_HOST, PHX_SCHEME), never from the request's Host or
  # X-Forwarded-Host, so a request with a forged host cannot plant a
  # poisoned link: invite and reset links, a message's `url` in the API,
  # a work request's `source.url` for connectors. The manifest's
  # `start_url` and a notification's address are paths on this install.
  use TechatWeb.ApiCase

  import Phoenix.LiveViewTest

  alias TechatWeb.RemoteIp

  # The Host header itself is `conn.host` in a test connection.
  @forged [
    {"x-forwarded-host", "evil.example.org"},
    {"x-forwarded-proto", "https"},
    {"x-forwarded-port", "8443"}
  ]

  setup do
    # Even from a trusted proxy, only the scheme is taken from it.
    RemoteIp.configure("127.0.0.0/8")
    on_exit(fn -> RemoteIp.configure("") end)
  end

  defp forge(conn) do
    conn = %{conn | host: "evil.example.org"}
    Enum.reduce(@forged, conn, fn {k, v}, c -> put_req_header(c, k, v) end)
  end

  defp own?(url), do: String.starts_with?(url, TechatWeb.Endpoint.url() <> "/")

  test "a message's url in the API", %{token: token} do
    conn =
      token
      |> api_conn([{"content-type", "application/json"} | @forged])
      |> Map.put(:host, "evil.example.org")
      |> dispatch(TechatWeb.Endpoint, :post, "/api/rooms/general/messages", ~s({"body": "hi"}))

    url = json!(conn, 201)["url"]
    assert own?(url), url
    refute url =~ "evil"

    conn = token |> api_conn(@forged) |> Map.put(:host, "evil.example.org")
    conn = dispatch(conn, TechatWeb.Endpoint, :get, "/api/rooms/general/messages")
    for message <- json!(conn, 200)["messages"], do: assert(own?(message["url"]))
  end

  test "a work request's source.url for the connector", %{
    sam: sam,
    general: general,
    agent: agent
  } do
    request_fixture(sam, general, agent, "@Claude please start")
    {_connector, ctoken} = connector_fixture(sam)

    conn =
      ctoken
      |> api_conn(@forged)
      |> Map.put(:host, "evil.example.org")
      |> dispatch(TechatWeb.Endpoint, :get, "/api/connector/work?wait=0")

    body = json!(conn, 200)
    assert own?(body["source"]["url"]), body["source"]["url"]
    refute body["text"] =~ "evil"
  end

  test "invite and reset links", %{owner: owner, sam: sam} do
    conn = build_conn() |> sign_in_member(owner) |> forge()
    {:ok, view, _} = live(conn, ~p"/members")

    html = view |> element("#create-invite") |> render_click()
    [link] = Regex.run(~r{https?://[^"<\s]+/invite\?token=[A-Za-z0-9_-]+}, html)
    assert own?(link), link

    html = view |> element("#member-#{sam.id} button", "Make reset link") |> render_click()
    [link] = Regex.run(~r{https?://[^"<\s]+/reset-password\?token=[A-Za-z0-9_-]+}, html)
    assert own?(link), link
  end

  test "the manifest's start_url is a path" do
    conn = build_conn() |> forge() |> get("/manifest.webmanifest")
    manifest = Jason.decode!(conn.resp_body)
    assert manifest["start_url"] == "/"
    refute conn.resp_body =~ "evil"
  end

  test "a notification's address is a path on this install" do
    assert Techat.Push.Payload.path!("/rooms/general") == "/rooms/general"
    assert Techat.Push.Payload.path!("https://evil.example.org/rooms") == "/"
    assert Techat.Push.Payload.path!("//evil.example.org/rooms") == "/"
  end
end
