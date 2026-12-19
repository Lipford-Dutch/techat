defmodule TechatWeb.LinkTest do
  use TechatWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Techat.{Instance, Link, Repo}
  alias Techat.Link.{Contract, Rooms, Events}
  alias Techat.Webhooks.Signature
  @base "/api/link/v1"
  setup :register_and_sign_in_owner

  setup do
    Techat.Limiter.reset(Link.PairLimiter)
    :ok
  end

  def fixture(file),
    do: File.read!("test/fixtures/link_v1/fixtures/valid/" <> file <> ".json") |> Jason.decode!()

  defp request(origin \\ "http://127.0.0.1:45678") do
    fixture("pair-response/cairn-issuer")
    |> Map.drop(["created_at", "connection_id"])
    |> put_in(["peer", "origin"], origin)
    |> Map.put("scopes", Link.scopes() ++ ["items:write"])
    |> Map.put("code", Link.mint(true, Link.scopes()))
  end

  defp client(token),
    do:
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("content-type", "application/json")

  defp paired do
    req = request()
    r = post(client("unused"), @base <> "/pair", Jason.encode!(req)) |> json_response(201)
    assert Contract.valid?("pair-response", r)
    {hd(Link.list()), r["credentials"]}
  end

  test "discovery, one use, digest and encrypted credentials, pause and peer revocation" do
    assert Contract.valid?(
             "discovery",
             get(build_conn(), "/.well-known/lipford-dutch.json") |> json_response(200)
           )

    req = request()
    {:ok, r} = Link.pair(req)
    assert Link.pair(req) == :pairing_code_invalid
    assert Link.pair(request()) == :invalid_request
    c = hd(Link.list())
    token = r["credentials"]["token"]
    assert c.digest == :crypto.hash(:sha256, token)
    refute c.encrypted =~ req["credentials"]["token"]
    assert {:ok, {_, creds}} = Link.secrets(c)
    assert creds == req["credentials"]

    for s <- [token, req["code"], creds["signing_secret"]] do
      refute Techat.LogRedact.redact("value #{s}") =~ s
    end

    assert :ok = Link.manage(c.key, "pause")
    doc = get(client(token), @base <> "/connection") |> json_response(200)
    assert doc["status"] == "paused" and Contract.valid?("connection", doc)

    assert json_response(post(client(token), @base <> "/events", "bad"), 423)["error"]["code"] ==
             "connection_paused"

    for _ <- 1..2 do
      doc = delete(client(token), @base <> "/connection") |> json_response(200)
      assert doc["status_reason"] == "peer_revoked" and Contract.valid?("connection", doc)
    end

    assert json_response(get(client(token), @base <> "/connection"), 401)
    assert Repo.reload!(c).encrypted == nil
  end

  test "private opt-in, five failures, expiration, restricted grants and per-IP limit" do
    req = Map.put(request(), "code", Link.mint(false, []))
    for _ <- 1..5, do: assert(Link.pair(req) == :address_not_allowed)
    assert Link.pair(req) == :pairing_code_invalid
    req = request()
    Repo.update_all(Link.Code, set: [expires: 0])
    assert Link.pair(req) == :pairing_code_invalid
    {:ok, r} = Link.pair(Map.put(request(), "code", Link.mint(true, [])))
    assert json_response(get(client(r["credentials"]["token"]), @base <> "/events"), 403)
    for _ <- 1..10, do: assert(json_response(post(client("unused"), @base <> "/pair", "{}"), 400))
    assert json_response(post(client("unused"), @base <> "/pair", "{}"), 429)
  end

  test "linked-only previews, stream controls and transactional cursor feed", %{
    scope: scope,
    owner: owner,
    conn: conn
  } do
    room = room_fixture(owner)
    m = message_fixture(owner, room, "hidden body")
    {:ok, view, _} = live(conn, "/rooms/" <> room.slug)
    refute render(view) =~ "Cairn"
    {c, creds} = paired()
    for _ <- 1..2, do: assert(:ok == Rooms.edit(scope, room, c.key, "3", "link.created"))
    assert render(view) =~ "Send to Cairn"

    refs = [
      %{"type" => "room", "id" => to_string(room.id)},
      %{"type" => "thread", "id" => to_string(m.id)},
      %{"url" => "https://wrong.example/rooms/1"}
    ]

    payload = Jason.encode!(%{protocol: "link/v1", refs: refs})
    res = post(client(creds["token"]), @base <> "/previews", payload) |> json_response(200)
    assert Contract.valid?("cairn-techat-previews-response", res)
    refute Jason.encode!(res) =~ "hidden body"

    assert [
             %{"preview" => %{"type" => "room"}},
             %{"preview" => %{"type" => "thread"}},
             %{"preview" => nil}
           ] = res["previews"]

    Link.manage(c.key, "pause")
    refute render(view) =~ "Send to Cairn"
    assert render(view) =~ "/projects/3"
    assert Rooms.edit(scope, room, c.key, "3", "link.deleted") == :error
    assert Link.manage(c.key, "forget").status == "revoked"
    assert Repo.reload!(c).encrypted == nil
  end

  test "signed raw events, duplicate, loop guard and quiet activity", %{
    owner: owner,
    scope: scope
  } do
    room = room_fixture(owner)
    {c, creds} = paired()
    :ok = Rooms.edit(scope, room, c.key, "3", "link.created")
    :ok = Rooms.edit(scope, room, c.key, "4", "link.created")
    page = Events.page(c, %{"limit" => "1"})
    assert Contract.valid?("events-page", page) and page["has_more"]
    assert Contract.valid?("cairn-techat-events", hd(page["events"]))

    assert [%{"links" => [%{"id" => "4"}]}] =
             Events.page(c, %{"after" => page["next_cursor"]})["events"]

    for file <-
          ~w(card-moved check-in-answered hill-chart-done hill-chart-over-the-hill todo-list-completed project-archived) do
      e = event(file, c, room)
      body = Jason.encode!(e, pretty: true)

      signed = fn ts ->
        Enum.reduce(
          Signature.headers(creds["signing_secret"], e["id"], ts, body),
          client(creds["token"]),
          fn {k, v}, conn -> put_req_header(conn, k, v) end
        )
      end

      now = System.system_time(:second)

      assert json_response(post(signed.(now - 301), @base <> "/events", body), 401)["error"][
               "code"
             ] == "timestamp_out_of_window"

      assert json_response(post(signed.(now), @base <> "/events", body <> " "), 401)["error"][
               "code"
             ] == "signature_invalid"

      for _ <- 1..2, do: assert(json_response(post(signed.(now), @base <> "/events", body), 200))
    end

    e =
      event("card-moved", c, room)
      |> Map.put("id", "evt_abcdefgh")
      |> Map.put("cause", page["next_cursor"])

    assert Events.accept(c, e) == :ok
    assert Events.accept(c, put_in(e, ["data", "body"], "private")) == :invalid_request

    assert Events.accept(c, put_in(e, ["subject", "url"], "https://wrong.example/x")) ==
             :invalid_request

    assert Repo.aggregate(Techat.Chat.Message, :count) == 0
    assert length(Rooms.state(room).activity) == 6

    for a <- Rooms.state(room).activity,
        do: assert(Contract.valid?("techat-room-activity-entry", a))

    assert :ok = Rooms.edit(scope, room, c.key, "3", "link.deleted")
    assert List.last(Events.page(c, %{})["events"])["type"] == "link.deleted"
  end

  defp event(file, c, room) do
    fixture("cairn-techat-events/cairn-" <> file)
    |> Jason.encode!()
    |> String.replace("https://cairn.example.com", c.peer["origin"])
    |> Jason.decode!()
    |> Map.put("links", [
      %{
        "app" => "techat",
        "type" => "room",
        "instance_id" => Instance.instance_id(),
        "id" => to_string(room.id),
        "url" => Rooms.room_url(room)
      }
    ])
  end

  test "initiator verifies the peer, sends a signed link, caches previews and retries one human command with the same key",
       %{owner: owner, scope: scope} do
    parent = self()
    peer = Map.merge(Link.identity(), %{"origin" => Link.origin(), "receives_push" => true})

    handler = fn conn, _ ->
      {:ok, body, conn} = read_body(conn)
      send(parent, {conn.method, conn.request_path, conn.req_headers, body})
      origin = "http://127.0.0.1:#{conn.port}"

      {status, response} =
        case conn.request_path do
          "/.well-known/lipford-dutch.json" ->
            {200, fixture("discovery/cairn-full")}

          "/api/link/v1/pair" ->
            {201,
             fixture("pair-response/cairn-issuer")
             |> put_in(["peer", "origin"], origin)
             |> Map.put("scopes", Link.scopes() ++ ["items:write"])}

          "/api/link/v1/connection" ->
            {200, Map.put(fixture("connection/active"), "peer", peer)}

          "/api/link/v1/events" ->
            {200, %{}}

          "/api/link/v1/previews" ->
            url = origin <> "/projects/3"

            {200,
             %{
               protocol: "link/v1",
               cache_seconds: 300,
               previews: [
                 %{
                   ref: %{url: url},
                   preview: %{
                     type: "project",
                     id: "3",
                     url: url,
                     title: "Website rebuild",
                     updated_at: Link.now()
                   }
                 }
               ]
             }}

          "/api/projects/3/items" ->
            req = Jason.decode!(body)

            response =
              fixture("cairn-techat-item-create-response/card-created")
              |> Map.put("external_ref", req["external_ref"])
              |> put_in(["item", "url"], origin <> "/projects/3/cards/88")
              |> put_in(["project", "url"], origin <> "/projects/3")

            {201, response}
        end

      send_resp(conn, status, Jason.encode!(response))
    end

    pid =
      start_supervised!({Bandit, plug: handler, ip: {127, 0, 0, 1}, port: 0, startup_log: false})

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    origin = "http://127.0.0.1:#{port}"
    code = Link.mint(true, Link.scopes())
    assert Link.connect(origin, code, false, Link.scopes()) == :error
    assert Link.connect(origin, code, true, Link.scopes()) == :ok
    assert_receive {"POST", "/api/link/v1/pair", _, raw}
    assert Contract.valid?("pair-request", Jason.decode!(raw))
    [c] = Link.list()
    :ok = Link.manage(c.key, "pause")
    :ok = Link.manage(c.key, "resume")
    room = room_fixture(owner)
    m = message_fixture(owner, room, "do not share")
    :ok = Rooms.edit(scope, room, c.key, "3", "link.created")
    Link.Worker.tick(c, System.system_time(:second), false)
    assert_receive {"POST", "/api/link/v1/events", headers, raw}
    h = Map.new(headers)
    secret = fixture("pair-response/cairn-issuer")["credentials"]["signing_secret"]

    assert Signature.verify(
             secret,
             h["webhook-id"],
             h["webhook-timestamp"],
             h["webhook-signature"],
             raw
           ) == :ok

    Rooms.refresh(room)
    Rooms.refresh(room)
    assert_receive {"POST", "/api/link/v1/previews", _, _}
    refute_received {"POST", "/api/link/v1/previews", _, _}
    [p] = Rooms.state(room).items
    assert p.preview["title"] == "Website rebuild"

    params = %{
      "message" => to_string(m.id),
      "project" => to_string(p.id),
      "type" => "message",
      "kind" => "card",
      "title" => "Fix Safari"
    }

    assert :error = Rooms.send_item(put_in(scope.member.kind, "agent"), room, params)

    for _ <- 1..2 do
      assert :ok = Rooms.send_item(scope, room, params)
      assert_receive {"POST", "/api/projects/3/items", headers, body}
      assert Map.new(headers)["idempotency-key"] == "techat:message:#{m.id}:cairn:card"
      assert Contract.valid?("cairn-techat-item-create-request", Jason.decode!(body))
      refute body =~ "do not share"
    end

    revoked = Link.manage(c.key, "disconnect")
    Link.Worker.tick(revoked, System.system_time(:second), false)
    assert_receive {"DELETE", "/api/link/v1/connection", _, _}
    assert Repo.reload!(c).encrypted == nil
  end

  test "the owner can mint a private one-time code with selected grants", %{conn: conn} do
    {:ok, view, _} = live(conn, "/admin")
    assert has_element?(view, "#connected-apps", "Connect another app by its address.")

    view
    |> form("#link-mint", %{"private" => "yes", "grants" => ["events:read"]})
    |> render_submit()

    assert has_element?(view, "#pair-code-value")
    row = Repo.one!(Link.Code)
    assert row.private
    assert row.scopes["to"] == ["events:read"]
    assert byte_size(row.digest) == 32
    assert (row.expires - System.system_time(:second)) in 598..600
  end

  test "peer link events mirror once without an echo, and cannot expose private rooms", %{
    owner: owner
  } do
    {c, _} = paired()
    open = room_fixture(owner)
    private = room_fixture(owner, %{kind: "private"})
    assert :ok = Events.accept(c, event("link-created", c, private))
    assert Rooms.state(private).projects == []
    e = Map.put(event("link-created", c, open), "id", "evt_openroom")
    assert :ok = Events.accept(c, e)
    assert :ok = Events.accept(c, e)
    assert [%{project_id: "3"}] = Rooms.state(open).projects
    assert :ok = Events.accept(c, event("link-deleted", c, open))
    assert Rooms.state(open).projects == []
    assert Events.page(c, %{})["events"] == []

    assert Rooms.previews(c, [%{"url" => Rooms.room_url(open)}])["previews"]
           |> hd()
           |> Map.fetch!("preview")
           |> is_nil()
  end
end
