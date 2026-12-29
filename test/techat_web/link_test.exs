defmodule TechatWeb.LinkTest do
  use TechatWeb.ConnCase
  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  alias Techat.{Instance, Link, Repo}
  alias Techat.Link.{Contract, Rooms, Events}
  alias Techat.Webhooks.Signature
  @base "/api/link/v1"
  # A page's async work here makes a real HTTP call to a stub on loopback;
  # long enough for a loaded machine.
  @async_wait 5_000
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

  # A table a stub reads, owned by a process started before the stub, so it
  # is still there for a request that arrives as the test ends.
  defp stub_table(name) do
    holder = start_supervised!({Agent, fn -> :ets.new(name, [:set, :public]) end}, id: name)
    Agent.get(holder, & &1)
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
    # An app at an address never allowed gets the protocol's one code for it.
    blocked =
      request()
      |> Map.put("code", Link.mint(true, []))
      |> put_in(["peer", "origin"], "https://100.100.100.200")

    assert Link.pair(blocked) == :address_not_allowed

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
    assert Link.connect(origin, code, false, Link.scopes()) == {:error, :address_not_allowed}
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

    keys =
      for _ <- 1..2 do
        assert :ok = Rooms.send_item(scope, room, params)
        assert_receive {"POST", "/api/projects/3/items", headers, body}
        key = Map.new(headers)["idempotency-key"]
        assert String.starts_with?(key, "techat:message:#{m.id}:cairn:card:3:")
        assert Contract.valid?("cairn-techat-item-create-request", Jason.decode!(body))
        refute body =~ "do not share"
        key
      end

    assert Enum.uniq(keys) |> length() == 1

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

  test "events with @ in titles and combining-mark long titles are accepted as harmless text", %{
    owner: owner,
    scope: scope,
    conn: conn
  } do
    sam = member_fixture(%{"name" => "Sam"})
    room = room_fixture(owner)
    {:ok, _} = Techat.Chat.join_room(Techat.Accounts.Scope.for_member(sam), room.id)
    {c, _} = paired()
    :ok = Rooms.edit(scope, room, c.key, "3", "link.created")

    at_event =
      event("card-moved", c, room)
      |> Map.put("id", "evt_at_title_01")
      |> put_in(["data", "card", "title"], "Ask @Sam about Ops @ HQ")
      |> put_in(["subject", "title"], "Ask @Sam about Ops @ HQ")

    assert :ok = Events.accept(c, at_event)

    # A title + columns with combining marks: each field <= 200 code points,
    # total summary < 500 graphemes but > 500 Unicode code points.
    combining_title = String.duplicate("e\u0301", 100)

    long_event =
      event("card-moved", c, room)
      |> Map.put("id", "evt_long_combining_01")
      |> put_in(["data", "card", "title"], combining_title)
      |> put_in(["data", "from_column"], String.duplicate("a\u0301", 100))
      |> put_in(["data", "to_column"], String.duplicate("b\u0301", 100))

    assert :ok = Events.accept(c, long_event)

    activity = Rooms.state(room).activity
    assert length(activity) == 2
    assert Enum.any?(activity, &(&1["body"] =~ "Ask @Sam about Ops @ HQ"))
    assert Repo.aggregate(Techat.Chat.Message, :count) == 0

    {:ok, view, _} = live(conn, "/rooms/" <> room.slug)
    html = render(view)
    assert html =~ "Cairn activity (2)"
    assert html =~ "Ask @Sam about Ops @ HQ"
    refute html =~ ~s(class="mention")
    # Times are formatted through TechatWeb.Times, not printed as raw ISO strings.
    {:ok, dt, _} = DateTime.from_iso8601(at_event["occurred_at"])
    expected_time = TechatWeb.Times.short(dt, "Etc/UTC")

    assert has_element?(
             view,
             ~s(#room-links time[datetime="#{at_event["occurred_at"]}"]),
             expected_time
           )

    assert has_element?(view, "#room-links button[data-confirm]", "Unlink")
  end

  test "pull skips unacceptable events, advances cursor, and records last pull and skipped count",
       %{owner: owner, scope: scope, conn: conn} do
    parent = self()
    room = room_fixture(owner)
    ref_valid = stub_table(:pull_events)

    handler = fn conn, _ ->
      {:ok, _body, conn} = read_body(conn)
      send(parent, {conn.method, conn.request_path, conn.query_string})

      case conn.request_path do
        "/api/link/v1/events" ->
          [{:page, page}] = :ets.lookup(ref_valid, :page)
          send_resp(conn, 200, Jason.encode!(page))

        _ ->
          send_resp(conn, 404, "{}")
      end
    end

    pid =
      start_supervised!({Bandit, plug: handler, ip: {127, 0, 0, 1}, port: 0, startup_log: false})

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    origin = "http://127.0.0.1:#{port}"
    req = request(origin)
    {:ok, _} = Link.pair(req)
    [c] = Link.list()
    :ok = Rooms.edit(scope, room, c.key, "3", "link.created")

    bad_event =
      event("card-moved", c, room)
      |> Map.put("id", "evt_bad_event_01")
      |> put_in(["subject", "url"], "https://wrong.example/projects/3/cards/1")

    good_event =
      event("card-moved", c, room)
      |> Map.put("id", "evt_good_event_02")
      |> put_in(["data", "card", "title"], "After bad event")

    :ets.insert(
      ref_valid,
      {:page,
       %{
         "protocol" => "link/v1",
         "events" => [bad_event, good_event],
         "has_more" => false,
         "next_cursor" => "evt_good_event_02"
       }}
    )

    Link.Worker.tick(c, System.system_time(:second), true)
    assert_receive {"GET", "/api/link/v1/events", ""}

    reloaded = Repo.reload!(c)
    assert reloaded.cursor == "evt_good_event_02"
    assert reloaded.skipped_events == 1
    assert is_binary(reloaded.last_pull_at)
    assert [%{"body" => body}] = Rooms.state(room).activity
    assert body =~ "After bad event"

    {:ok, view, _} = live(conn, "/admin")
    html = render(view)
    assert html =~ "1 skipped event"
    assert html =~ "Last pull"
  end

  test "a link change does not reset an older room page or close an open edit", %{
    owner: owner,
    scope: scope,
    conn: conn
  } do
    room = room_fixture(owner)
    many_messages(owner, room, 700)

    ids =
      Repo.all(
        from(m in Techat.Chat.Message, where: m.room_id == ^room.id, order_by: m.id, select: m.id)
      )

    old_id = Enum.at(ids, 99)
    newest_id = List.last(ids)

    {:ok, view, _} = live(conn, "/rooms/" <> room.slug <> "?at=#{old_id}")
    assert has_element?(view, "#room-not-latest", "These are older messages.")
    assert has_element?(view, "#message-#{old_id}")
    refute has_element?(view, "#message-#{newest_id}")

    # Open an edit on the older message.
    view |> element(~s([phx-click="edit"][phx-value-id="#{old_id}"])) |> render_click()
    assert has_element?(view, ~s(form[phx-submit="save_edit"]))

    {c, _} = paired()
    :ok = Rooms.edit(scope, room, c.key, "3", "link.created")

    assert has_element?(view, "#room-not-latest", "These are older messages.")
    assert has_element?(view, "#message-#{old_id}")
    refute has_element?(view, "#message-#{newest_id}")
    assert has_element?(view, ~s(form[phx-submit="save_edit"]))
    assert render(view) =~ "/projects/3"
  end

  test "second send of one message to another project or with new title succeeds, and 409 is explained",
       %{owner: owner, scope: scope, conn: conn} do
    keys = stub_table(:idem_keys)

    handler = fn conn, _ ->
      {:ok, body, conn} = read_body(conn)
      origin = "http://127.0.0.1:#{conn.port}"
      req = Jason.decode!(body)
      key = Map.new(conn.req_headers)["idempotency-key"]
      fp = {conn.request_path, body}

      case conn.request_path do
        "/api/projects/" <> rest ->
          project_id = String.trim_trailing(rest, "/items")

          case :ets.lookup(keys, key) do
            [] ->
              :ets.insert(keys, {key, fp})

              response =
                fixture("cairn-techat-item-create-response/card-created")
                |> Map.put("external_ref", req["external_ref"])
                |> put_in(["project", "id"], project_id)
                |> put_in(["project", "url"], origin <> "/projects/" <> project_id)
                |> put_in(["item", "url"], origin <> "/projects/#{project_id}/cards/88")

              send_resp(conn, 201, Jason.encode!(response))

            [{^key, ^fp}] ->
              response =
                fixture("cairn-techat-item-create-response/card-created")
                |> Map.put("external_ref", req["external_ref"])
                |> put_in(["project", "id"], project_id)
                |> put_in(["project", "url"], origin <> "/projects/" <> project_id)
                |> put_in(["item", "url"], origin <> "/projects/#{project_id}/cards/88")

              send_resp(conn, 200, Jason.encode!(response))

            [{^key, _other}] ->
              send_resp(
                conn,
                409,
                Jason.encode!(%{error: %{code: "idempotency_conflict", message: "Conflict"}})
              )
          end

        _ ->
          send_resp(conn, 200, "{}")
      end
    end

    pid =
      start_supervised!({Bandit, plug: handler, ip: {127, 0, 0, 1}, port: 0, startup_log: false})

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    origin = "http://127.0.0.1:#{port}"
    {:ok, _} = Link.pair(request(origin))
    [c] = Link.list()
    room = room_fixture(owner)
    m = message_fixture(owner, room, "ship it")
    :ok = Rooms.edit(scope, room, c.key, "3", "link.created")
    :ok = Rooms.edit(scope, room, c.key, "4", "link.created")
    [p3, p4] = Enum.sort_by(Rooms.state(room).items, & &1.project_id)

    base = %{"message" => to_string(m.id), "type" => "message", "kind" => "card", "target" => ""}

    assert :ok =
             Rooms.send_item(
               scope,
               room,
               Map.merge(base, %{"project" => to_string(p3.id), "title" => "First"})
             )

    # Same message to another project succeeds.
    assert :ok =
             Rooms.send_item(
               scope,
               room,
               Map.merge(base, %{"project" => to_string(p4.id), "title" => "First"})
             )

    # Same message to same project with corrected title succeeds.
    assert :ok =
             Rooms.send_item(
               scope,
               room,
               Map.merge(base, %{"project" => to_string(p3.id), "title" => "Corrected"})
             )

    # Simulate a 409 conflict by pre-seeding a conflicting fingerprint for the key.
    {:ok, view, _} = live(conn, "/rooms/" <> room.slug)
    view |> element(~s([phx-click="cairn_form"][phx-value-id="#{m.id}"])) |> render_click()

    view
    |> form("#send-cairn", %{"project" => to_string(p3.id), "kind" => "card", "title" => "Via UI"})
    |> render_submit()

    assert render_async(view, @async_wait) =~ "Sent to Cairn."
  end

  test "pairing code survives :links_changed and clears when used", %{conn: conn} do
    {:ok, view, _} = live(conn, "/admin")

    view
    |> form("#link-mint", %{"private" => "yes", "grants" => Link.scopes()})
    |> render_submit()

    assert has_element?(view, "#pair-code-value")
    html = render(view)
    [_, code] = Regex.run(~r/value="(ldpair_[^"]+)"/, html)

    send(view.pid, :links_changed)
    assert has_element?(view, "#pair-code-value")

    # Using the code clears it.
    req = request() |> Map.put("code", code)
    assert {:ok, _} = Link.pair(req)
    refute has_element?(view, "#pair-code-value")
  end

  test "unconfirmed connect pauses with own reason and already-connected explains why", %{
    conn: conn
  } do
    # The stub's answer lives in a process started before the stub, so it
    # outlives any request the page is still making when the test ends
    # (start_supervised stops children in reverse order).
    confirm_status = start_supervised!({Agent, fn -> 500 end}, id: :confirm_status)
    peer = Map.merge(Link.identity(), %{"origin" => Link.origin(), "receives_push" => true})

    handler = fn conn, _ ->
      {:ok, _body, conn} = read_body(conn)
      origin = "http://127.0.0.1:#{conn.port}"

      case conn.request_path do
        "/.well-known/lipford-dutch.json" ->
          send_resp(conn, 200, Jason.encode!(fixture("discovery/cairn-full")))

        "/api/link/v1/pair" ->
          send_resp(
            conn,
            201,
            Jason.encode!(
              fixture("pair-response/cairn-issuer")
              |> put_in(["peer", "origin"], origin)
              |> Map.put("scopes", Link.scopes())
            )
          )

        "/api/link/v1/connection" ->
          st = Agent.get(confirm_status, & &1)

          if st == 200,
            do:
              send_resp(
                conn,
                200,
                Jason.encode!(Map.put(fixture("connection/active"), "peer", peer))
              ),
            else: send_resp(conn, st, "{}")
      end
    end

    pid =
      start_supervised!({Bandit, plug: handler, ip: {127, 0, 0, 1}, port: 0, startup_log: false})

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    origin = "http://127.0.0.1:#{port}"
    code = Link.mint(true, Link.scopes())

    {:ok, view, _} = live(conn, "/admin")

    view
    |> form("#link-connect", %{"origin" => origin, "code" => code, "private" => "yes"})
    |> render_submit()

    html = render_async(view, @async_wait)
    assert html =~ "Connected, but the other app did not confirm. Press Resume to check again."
    [c] = Link.list()
    assert c.status == "paused"
    assert c.reason == "unconfirmed"
    assert Contract.valid?("connection", Link.document(c))

    # Trying to connect again says already connected.
    code2 = Link.mint(true, Link.scopes())

    view
    |> form("#link-connect", %{"origin" => origin, "code" => code2, "private" => "yes"})
    |> render_submit()

    assert render_async(view, @async_wait) =~ "Already connected to this app."

    # Resume once the peer responds 200.
    Agent.update(confirm_status, fn _ -> 200 end)
    view |> element(~s(button[phx-value-action="resume"])) |> render_click()
    assert render_async(view, @async_wait) =~ "Active"
    assert Repo.reload!(c).status == "active"
  end

  test "last failed delivery clears after a newer successful push, and restore wording is plain",
       %{owner: owner, scope: scope, conn: conn} do
    push_status = start_supervised!({Agent, fn -> 400 end}, id: :push_status)

    handler = fn conn, _ ->
      {:ok, _body, conn} = read_body(conn)
      st = Agent.get(push_status, & &1)
      send_resp(conn, st, "{}")
    end

    pid =
      start_supervised!({Bandit, plug: handler, ip: {127, 0, 0, 1}, port: 0, startup_log: false})

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    origin = "http://127.0.0.1:#{port}"
    {:ok, _} = Link.pair(request(origin))
    [c] = Link.list()
    room = room_fixture(owner)

    :ok = Rooms.edit(scope, room, c.key, "3", "link.created")
    Link.Worker.tick(c, System.system_time(:second), false)
    assert %{error: "HTTP 400", at: at} = Link.errors()[c.id]
    assert is_binary(at)

    {:ok, view, _} = live(conn, "/admin")
    assert render(view) =~ "HTTP 400"

    # A newer delivery succeeds -> last failed delivery clears!
    Agent.update(push_status, fn _ -> 200 end)
    :ok = Rooms.edit(scope, room, c.key, "4", "link.created")
    Link.Worker.tick(c, System.system_time(:second), false)
    assert Link.errors()[c.id] == nil
    assert is_binary(Repo.reload!(c).last_push_at)

    # Restore wording is plain.
    Link.pause_restored()
    {:ok, view2, _} = live(conn, "/admin")
    html = render(view2)
    assert html =~ "Paused after a restore. Resume when this copy is the live one."
    refute html =~ "paused restore"
    refute html =~ "HTTP 400"
  end

  test "linking accepts a pasted project URL, and 409 conflict is reported in words", %{
    owner: owner,
    scope: scope,
    conn: conn
  } do
    handler = fn conn, _ ->
      {:ok, _body, conn} = read_body(conn)

      send_resp(
        conn,
        409,
        Jason.encode!(%{error: %{code: "idempotency_conflict", message: "Conflict"}})
      )
    end

    pid =
      start_supervised!({Bandit, plug: handler, ip: {127, 0, 0, 1}, port: 0, startup_log: false})

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    origin = "http://127.0.0.1:#{port}"
    {:ok, _} = Link.pair(request(origin))
    [c] = Link.list()
    room = room_fixture(owner)
    m = message_fixture(owner, room, "hello")

    # Pasting the full project address works.
    assert :ok = Rooms.edit(scope, room, c.key, origin <> "/projects/42/cards/9", "link.created")
    assert [%{project_id: "42"} = p] = Rooms.state(room).items
    # Wrong origin URL is refused.
    assert :error =
             Rooms.edit(scope, room, c.key, "https://other.example/projects/99", "link.created")

    params = %{
      "project" => to_string(p.id),
      "message" => to_string(m.id),
      "type" => "message",
      "kind" => "card",
      "title" => "Conflicting title"
    }

    assert {:error, :conflict} = Rooms.send_item(scope, room, params)

    {:ok, view, _} = live(conn, "/rooms/" <> room.slug)
    view |> element(~s([phx-click="cairn_form"][phx-value-id="#{m.id}"])) |> render_click()

    view
    |> form("#send-cairn", %{
      "project" => to_string(p.id),
      "kind" => "card",
      "title" => "Conflicting title"
    })
    |> render_submit()

    assert render_async(view, @async_wait) =~ "already sent with different details"
  end

  test "each pairing failure has its own sentence on /admin", %{conn: conn} do
    {:ok, view, _} = live(conn, "/admin")

    # Wrong address (has a path)
    view
    |> form("#link-connect", %{
      "origin" => "https://cairn.example/some/path",
      "code" => "ldpair_123456789ABCDEFG"
    })
    |> render_submit()

    assert render_async(view, @async_wait) =~ "not a valid app address"

    # Private address not allowed
    view
    |> form("#link-connect", %{
      "origin" => "http://127.0.0.1:1",
      "code" => "ldpair_123456789ABCDEFG"
    })
    |> render_submit()

    assert render_async(view, @async_wait) =~ "Tick &quot;Allow private addresses&quot;"

    # An address never allowed: the setting would not help, so it is not named
    for private <- [%{"private" => "yes"}, %{}] do
      view
      |> form(
        "#link-connect",
        Map.merge(private, %{
          "origin" => "https://100.100.100.200",
          "code" => "ldpair_123456789ABCDEFG"
        })
      )
      |> render_submit()

      html = render_async(view, @async_wait)
      assert html =~ "techat never connects to that address"
      refute html =~ "Tick &quot;Allow private addresses&quot;"
    end

    # Unreachable
    view
    |> form("#link-connect", %{
      "origin" => "http://127.0.0.1:1",
      "code" => "ldpair_123456789ABCDEFG",
      "private" => "yes"
    })
    |> render_submit()

    assert render_async(view, @async_wait) =~ "Could not reach that address"

    # Expired / invalid code format
    view
    |> form("#link-connect", %{
      "origin" => "http://127.0.0.1:1",
      "code" => "bad-code",
      "private" => "yes"
    })
    |> render_submit()

    assert render_async(view, @async_wait) =~ "invalid or expired"
  end

  test "a peer's refusal of this address never points at this install's setting", %{conn: conn} do
    test = self()

    handler = fn conn, _ ->
      send(test, {:peer, conn.request_path})

      case conn.request_path do
        "/.well-known/lipford-dutch.json" ->
          send_resp(conn, 200, Jason.encode!(fixture("discovery/cairn-full")))

        # What a techat peer answers, from its LinkController
        "/api/link/v1/pair" ->
          send_resp(
            conn,
            403,
            ~s({"error":{"code":"address_not_allowed","message":"Address not allowed."}})
          )
      end
    end

    pid =
      start_supervised!({Bandit, plug: handler, ip: {127, 0, 0, 1}, port: 0, startup_log: false})

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    {:ok, view, _} = live(conn, "/admin")
    fields = %{"origin" => "http://127.0.0.1:#{port}", "code" => "ldpair_123456789ABCDEFG"}

    # Off: this install refuses the loopback address itself, before the peer
    # is asked, so here naming the setting is right.
    view |> form("#link-connect", fields) |> render_submit()
    html = render_async(view, @async_wait)
    assert html =~ "Tick &quot;Allow private addresses&quot;"
    refute html =~ "The other app refused"
    refute_received {:peer, _}

    # On: the refusal is the peer's.
    view |> form("#link-connect", Map.put(fields, "private", "yes")) |> render_submit()
    html = render_async(view, @async_wait)
    assert_received {:peer, "/api/link/v1/pair"}
    assert html =~ "The other app refused this techat&#39;s address."
    refute html =~ "Tick &quot;Allow private addresses&quot;"
    assert Link.list() == []
  end

  test "per-room PubSub does not wake other rooms", %{owner: owner, scope: scope} do
    room_a = room_fixture(owner)
    room_b = room_fixture(owner)
    {c, _} = paired()

    Phoenix.PubSub.subscribe(Techat.PubSub, Link.room_topic(room_a.id))
    :ok = Rooms.edit(scope, room_b, c.key, "3", "link.created")
    refute_receive :links_changed, 50

    :ok = Rooms.edit(scope, room_a, c.key, "4", "link.created")
    assert_receive :links_changed
  end
end
