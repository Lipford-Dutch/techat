defmodule TechatWeb.Api.ConnectorTest do
  # A stand-in connector drives the connector routes as docs/CONNECTOR-API.md says.
  use TechatWeb.ApiCase

  import Ecto.Query
  alias Techat.{Chat, Repo, Work}
  alias Techat.Work.Request

  setup %{sam: sam} do
    {connector, ctoken} = connector_fixture(sam)
    %{connector: connector, ctoken: ctoken}
  end

  defp take(token, wait \\ 0), do: get_api(token, "/api/connector/work?wait=#{wait}")

  defp report(token, id, action, body),
    do: post_json(token, "/api/connector/work/#{id}/#{action}", body)

  # The connector routes' error shape: {"error": "..."}.
  defp cerror!(conn, status) do
    assert %{"error" => message} = json!(conn, status)
    assert is_binary(message)
    message
  end

  defp age_hand_out(id, seconds) do
    at = DateTime.add(DateTime.utc_now(:second), -seconds)
    Repo.update_all(from(r in Request, where: r.id == ^id), set: [handed_out_at: at])
  end

  describe "the whole path" do
    test "queued, handed out once, started, read, finished",
         %{sam: sam, general: g, agent: agent, ctoken: ct} do
      request = request_fixture(sam, g, agent, "Fix the sign-in page\n\nOn Safari.")

      work = json!(take(ct), 200)
      assert work["id"] == request.id
      assert work["status"] == "queued"
      assert work["handed_out"] == true
      assert is_binary(work["claim"]) and byte_size(work["claim"]) == 32
      assert work["agent"] == %{"id" => agent.id, "name" => "Claude"}

      assert work["scope"] == %{
               "kind" => "room",
               "id" => g.id,
               "name" => g.name,
               "slug" => "general"
             }

      url = TechatWeb.Endpoint.url() <> "/rooms/general/threads/#{request.message_id}"

      assert work["source"] == %{
               "kind" => "message",
               "id" => request.message_id,
               "thread" => request.message_id,
               "title" => "Fix the sign-in page",
               "url" => url
             }

      assert work["text"] == "Fix the sign-in page\n\nOn Safari.\n\n" <> url
      assert work["requested_by"] == %{"id" => sam.id, "name" => "Sam"}

      for key <- ~w(started_at ended_at exit_status reason),
          do: assert(work[key] == nil)

      # Handed out once: a second take finds nothing.
      assert take(ct).status == 204

      started = json!(report(ct, request.id, "started", %{claim: work["claim"]}), 200)
      assert started["status"] == "started"
      assert is_binary(started["started_at"])
      refute Map.has_key?(started, "claim")

      read = json!(get_api(ct, "/api/connector/work/#{request.id}"), 200)
      assert read["status"] == "started"
      refute Map.has_key?(read, "claim")

      done =
        json!(
          report(ct, request.id, "finished", %{claim: work["claim"], exit_status: 0}),
          200
        )

      assert done["status"] == "finished"
      assert done["exit_status"] == 0
      assert done["reason"] == nil
      assert is_binary(done["ended_at"])
    end

    test "a non-zero exit fails, in words", %{sam: sam, general: g, agent: agent, ctoken: ct} do
      for {status, words} <- [
            {2, "ended with exit status 2"},
            {125, "the connector stopped or restarted while the session was running"},
            {126, "the folder or the program in the connector's config cannot be used"},
            {127, "the program in the connector's config was not found"},
            {-1, "ended with exit status -1"}
          ] do
        request = request_fixture(sam, g, agent)
        %{"claim" => claim} = json!(take(ct), 200)
        json!(report(ct, request.id, "started", %{claim: claim}), 200)

        failed =
          json!(report(ct, request.id, "finished", %{claim: claim, exit_status: status}), 200)

        assert failed["status"] == "failed"
        assert failed["exit_status"] == status
        assert failed["reason"] == words
      end
    end

    test "declined fails with the reason in words", %{
      sam: sam,
      general: g,
      agent: agent,
      ctoken: ct
    } do
      request = request_fixture(sam, g, agent)
      %{"claim" => claim} = json!(take(ct), 200)

      declined =
        json!(report(ct, request.id, "declined", %{claim: claim, reason: "no_mapping"}), 200)

      assert declined["status"] == "failed"

      assert declined["reason"] ==
               "This room has no folder in your connector config, so nothing was started."

      # The thread shows it.
      {:ok, message} = Chat.get_message(Scope.for_member(sam), request.message_id)
      assert [%{status: "failed"}] = message.work_requests

      # Same 409 rules as started: it is no longer queued.
      body = json!(report(ct, request.id, "declined", %{claim: claim, reason: "busy"}), 409)
      assert body["work"]["status"] == "failed"
      assert is_binary(body["error"])
    end

    test "cancelled while queued, and while started", %{
      sam: sam,
      general: g,
      agent: agent,
      ctoken: ct
    } do
      queued = request_fixture(sam, g, agent)
      {:ok, _} = Work.cancel(Scope.for_member(sam), queued.id)
      assert take(ct).status == 204
      assert json!(get_api(ct, "/api/connector/work/#{queued.id}"), 200)["status"] == "cancelled"

      running = request_fixture(sam, g, agent)
      %{"claim" => claim} = json!(take(ct), 200)
      json!(report(ct, running.id, "started", %{claim: claim}), 200)
      {:ok, _} = Work.cancel(Scope.for_member(sam), running.id)
      assert json!(get_api(ct, "/api/connector/work/#{running.id}"), 200)["status"] == "cancelled"

      body = json!(report(ct, running.id, "finished", %{claim: claim, exit_status: 0}), 409)
      assert body["work"]["status"] == "cancelled"
    end

    test "not started in 2 minutes: requeued once, then failed",
         %{sam: sam, general: g, agent: agent, ctoken: ct} do
      request = request_fixture(sam, g, agent)
      %{"claim" => first} = json!(take(ct), 200)
      age_hand_out(request.id, 121)
      :ok = Work.sweep()
      assert %{status: "queued", handed_out_at: nil} = Repo.get!(Request, request.id)

      # A stale claim is refused with the request as it stands.
      body = json!(report(ct, request.id, "started", %{claim: first}), 409)
      assert body["work"]["status"] == "queued"
      assert body["work"]["handed_out"] == false

      %{"claim" => second} = json!(take(ct), 200)
      assert second != first
      body = json!(report(ct, request.id, "started", %{claim: first}), 409)
      assert body["error"] =~ "claim is not the current one"
      assert body["work"]["handed_out"] == true

      age_hand_out(request.id, 121)
      :ok = Work.sweep()

      assert %{status: "failed", reason: "no connector reported it started"} =
               Repo.get!(Request, request.id)
    end

    test "started and not finished in 12 hours fails", %{
      sam: sam,
      general: g,
      agent: agent,
      ctoken: ct
    } do
      request = request_fixture(sam, g, agent)
      %{"claim" => claim} = json!(take(ct), 200)
      json!(report(ct, request.id, "started", %{claim: claim}), 200)
      :ok = Work.sweep(DateTime.add(DateTime.utc_now(:second), 12 * 3600 + 1))

      assert %{status: "failed", reason: "did not finish within 12 hours"} =
               Repo.get!(Request, request.id)
    end

    test "access lost is cancelled on the next connector call",
         %{sam: sam, general: g, agent: agent, ctoken: ct} do
      request = request_fixture(sam, g, agent)
      %{"claim" => claim} = json!(take(ct), 200)
      json!(report(ct, request.id, "started", %{claim: claim}), 200)
      # Archive the room without the hook that rechecks at once.
      Repo.update_all(from(r in Techat.Chat.Room, where: r.id == ^g.id),
        set: [archived_at: DateTime.utc_now(:second)]
      )

      read = json!(get_api(ct, "/api/connector/work/#{request.id}"), 200)
      assert read["status"] == "cancelled"
      assert read["reason"] == "its room was archived"
    end
  end

  describe "who may" do
    test "a member not allowed cannot start the agent by any API route",
         %{sam: sam, general: g, agent: agent, token: agent_token} do
      lee = member_fixture(%{name: "Lee"})
      {_c, lee_ct} = connector_fixture(lee)
      request = request_fixture(sam, g, agent)

      # Lee's connector sees none of Sam's agents' work.
      assert take(lee_ct).status == 204
      assert cerror!(get_api(lee_ct, "/api/connector/work/#{request.id}"), 404)
      assert cerror!(report(lee_ct, request.id, "started", %{claim: "x"}), 404)
      assert cerror!(report(lee_ct, request.id, "finished", %{claim: "x", exit_status: 0}), 404)
      assert cerror!(report(lee_ct, request.id, "declined", %{claim: "x", reason: "busy"}), 404)
      # Even a malformed body says 404 for someone else's request.
      assert cerror!(report(lee_ct, request.id, "started", %{}), 404)

      # The agent's token is no connector token.
      assert cerror!(take(agent_token), 401)
      assert Repo.get!(Request, request.id).handed_out_at == nil
    end

    test "a connector token is refused by agent routes and /mcp",
         %{ctoken: ct} do
      assert error!(get_api(ct, "/api/rooms"), 401) == "unauthorized"
      assert error!(get_api(ct, "/api/mentions"), 401) == "unauthorized"
      assert error!(post_json(ct, "/api/rooms/general/messages", %{body: "x"}), 401)

      conn =
        post_json(ct, "/mcp", %{jsonrpc: "2.0", id: 1, method: "tools/list"}, [
          {"accept", "application/json, text/event-stream"}
        ])

      assert conn.status == 401
    end

    test "401 before 404: request 0 tests a token", %{ctoken: ct} do
      assert cerror!(get_api(nil, "/api/connector/work/0"), 401)
      assert cerror!(get_api("tcc_" <> String.duplicate("1", 43), "/api/connector/work/0"), 401)
      assert cerror!(get_api(ct, "/api/connector/work/0"), 404)

      # More than one space after the scheme is the same token (RFC 7235).
      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer   " <> ct)
        |> get("/api/connector/work/0")

      assert cerror!(conn, 404)
    end

    test "a revoked connector, or one whose person was deactivated, is refused",
         %{sam: sam, owner: owner, connector: c, ctoken: ct} do
      {_c2, ct2} = connector_fixture(sam, "Desktop")
      :ok = Work.revoke_connector(Scope.for_member(sam), c.id)
      assert cerror!(take(ct), 401)
      assert take(ct2).status == 204
      {:ok, _} = Techat.Accounts.Admin.deactivate_member(Scope.for_member(owner), sam.id)
      assert cerror!(take(ct2), 401)
    end

    test "the token is stored only as a digest", %{ctoken: ct, connector: c} do
      assert "tcc_" <> rest = ct
      assert byte_size(rest) == 43
      assert rest =~ ~r/\A[1-9A-HJ-NP-Za-km-z]+\z/
      assert c.token_hash == :crypto.hash(:sha256, ct)
      refute Repo.get!(Techat.Work.Connector, c.id).token_hash == ct
    end

    test "checking in marks the connector seen", %{connector: c, ctoken: ct} do
      assert Repo.get!(Techat.Work.Connector, c.id).last_seen_at == nil
      take(ct)
      assert Repo.get!(Techat.Work.Connector, c.id).last_seen_at
    end

    test "the limits are keyed on the connector and its person, not the token value",
         %{sam: sam, ctoken: ct} do
      Application.put_env(:techat, Techat.Work.ConnectorLimiter, per_connector: 3, per_person: 5)
      on_exit(fn -> Application.delete_env(:techat, Techat.Work.ConnectorLimiter) end)

      for _ <- 1..3, do: assert(take(ct).status == 204)
      assert cerror!(take(ct), 429)

      # A second connector of the same person shares the person's limit.
      {_c2, ct2} = connector_fixture(sam, "Desktop")
      assert take(ct2).status == 204
      assert take(ct2).status == 204
      assert cerror!(take(ct2), 429)

      # Revoking a connector and making another does not lift the person's limit.
      {_c3, ct3} = connector_fixture(sam, "Spare")
      assert cerror!(take(ct3), 429)
    end

    test "120 requests a minute per connector, then 429 with Retry-After", %{ctoken: ct} do
      for _ <- 1..120, do: assert(take(ct).status == 204)
      conn = take(ct)
      assert cerror!(conn, 429)
      assert [seconds] = get_resp_header(conn, "retry-after")
      assert String.to_integer(seconds) in 1..60
    end
  end

  describe "concurrency" do
    test "two connectors asking at once never get the same request (50 runs)",
         %{sam: sam, general: g, agent: agent, ctoken: ct} do
      {_c2, ct2} = connector_fixture(sam, "Second")

      for _ <- 1..50 do
        request_fixture(sam, g, agent)

        statuses =
          [ct, ct2]
          |> Enum.map(fn token -> Task.async(fn -> take(token) end) end)
          |> Enum.map(&Task.await/1)
          |> Enum.map(& &1.status)
          |> Enum.sort()

        assert statuses == [200, 204]
      end

      assert Repo.aggregate(from(r in Request, where: r.hand_outs != 1), :count) == 0
    end

    test "the bounded wait returns as soon as work is queued, holding no connection",
         %{sam: sam, general: g, agent: agent, ctoken: ct} do
      message = message_fixture(sam, g, "Soon")
      started = System.monotonic_time(:millisecond)
      waiter = Task.async(fn -> take(ct, 20) end)
      Process.sleep(150)

      # Parked in `receive`, not in a query: the insert below needs the
      # write lock and gets it.
      assert {:current_function, {Techat.Work.Queue, :take_until, 3}} =
               Process.info(waiter.pid, :current_function)

      {:ok, request} = Work.ask_to_start(Scope.for_member(sam), message.id, agent.id)
      conn = Task.await(waiter, 5_000)
      assert json!(conn, 200)["id"] == request.id
      assert System.monotonic_time(:millisecond) - started < 3_000
    end

    test "a connector revoked while its take waits gets 401 at once, and nothing is handed out",
         %{sam: sam, general: g, agent: agent, connector: c, ctoken: ct} do
      waiter = Task.async(fn -> take(ct, 20) end)
      Process.sleep(150)
      started = System.monotonic_time(:millisecond)
      :ok = Work.revoke_connector(Scope.for_member(sam), c.id)
      assert cerror!(Task.await(waiter, 5_000), 401)
      assert System.monotonic_time(:millisecond) - started < 3_000

      request = request_fixture(sam, g, agent)

      assert %{status: "queued", handed_out_at: nil, hand_outs: 0} =
               Repo.get!(Request, request.id)
    end

    test "the hand-out itself re-reads the connector: revoked without a signal, still nothing",
         %{sam: sam, general: g, agent: agent, connector: c, ctoken: ct} do
      waiter = Task.async(fn -> take(ct, 20) end)
      Process.sleep(150)
      # The row goes with no broadcast; the queued work wakes the waiter.
      Repo.delete_all(from(x in Techat.Work.Connector, where: x.id == ^c.id))
      request = request_fixture(sam, g, agent)
      assert cerror!(Task.await(waiter, 5_000), 401)

      assert %{status: "queued", handed_out_at: nil, hand_outs: 0} =
               Repo.get!(Request, request.id)
    end

    test "a person deactivated while their connector waits: 401, nothing handed out",
         %{owner: owner, sam: sam, general: g, agent: agent, ctoken: ct} do
      request = request_fixture(sam, g, agent)
      {:ok, _} = Work.cancel(Scope.for_member(sam), request.id)
      waiter = Task.async(fn -> take(ct, 20) end)
      Process.sleep(150)
      {:ok, _} = Techat.Accounts.Admin.deactivate_member(Scope.for_member(owner), sam.id)
      assert cerror!(Task.await(waiter, 5_000), 401)
      assert Repo.aggregate(from(r in Request, where: r.hand_outs > 0), :count) == 0
    end

    test "a wait with nothing to take answers 204 at its limit", %{ctoken: ct} do
      started = System.monotonic_time(:millisecond)
      assert take(ct, 1).status == 204
      assert System.monotonic_time(:millisecond) - started >= 1_000
    end
  end

  describe "malformed input" do
    setup %{sam: sam, general: g, agent: agent, ctoken: ct} do
      request = request_fixture(sam, g, agent)
      %{"claim" => claim} = json!(take(ct), 200)
      %{request: request, claim: claim}
    end

    test "started, finished and declined check their fields",
         %{request: r, claim: claim, ctoken: ct} do
      for action <- ~w(started finished declined) do
        assert cerror!(report(ct, r.id, action, %{}), 422) == "claim is required."
        assert cerror!(report(ct, r.id, action, %{claim: 5}), 422) == "claim must be text."
        assert cerror!(report(ct, r.id, action, %{claim: nil}), 422) == "claim is required."
        assert cerror!(report(ct, r.id, action, "[1, 2]"), 422) == "claim is required."
        assert cerror!(report(ct, r.id, action, ~s({"claim": )), 400)
        assert cerror!(report(ct, "#{r.id}.json", action, %{claim: claim}), 404)
      end

      json!(report(ct, r.id, "started", %{claim: claim}), 200)

      for {value, message} <- [
            {nil, "exit_status is required."},
            {"0", "exit_status must be a whole number."},
            {1.5, "exit_status must be a whole number."},
            {2_147_483_648, "exit_status must fit in 32 bits."},
            {-2_147_483_649, "exit_status must fit in 32 bits."}
          ] do
        assert cerror!(report(ct, r.id, "finished", %{claim: claim, exit_status: value}), 422) ==
                 message
      end

      assert cerror!(report(ct, r.id, "finished", %{claim: claim}), 422) ==
               "exit_status is required."

      assert cerror!(report(ct, r.id, "declined", %{claim: claim, reason: "no folder"}), 422) =~
               "reason must be one of"

      assert json!(report(ct, r.id, "finished", %{claim: claim, exit_status: 2_147_483_647}), 200)
    end

    test "ids with a format suffix or that are not digits are 404", %{request: r, ctoken: ct} do
      for id <- ["#{r.id}.json", "#{r.id}.0", "0#{r.id}", "abc", "99999999999999999999"] do
        assert cerror!(get_api(ct, "/api/connector/work/#{id}"), 404)
      end
    end

    test "ids past 64 bits are 404, never a crash", %{request: r, claim: claim, ctoken: ct} do
      for id <- ["9223372036854775808", "9223372036854775807", "18446744073709551616"] do
        assert cerror!(get_api(ct, "/api/connector/work/#{id}"), 404)
        assert cerror!(report(ct, id, "started", %{claim: claim}), 404)
      end

      assert json!(get_api(ct, "/api/connector/work/#{r.id}"), 200)
    end

    test "a query string that is not valid UTF-8, or a bad escape, answers JSON 400",
         %{ctoken: ct} do
      for q <- ["wait=%FF", "wait=%E0%A4", "%FF=1", "x=%E0%A4%A"] do
        assert cerror!(get_api(ct, "/api/connector/work?#{q}"), 400)
      end

      assert cerror!(get_api(ct, "/api/connector/work/%FF"), 400)
      # Plug keeps an escape that is not one as text: a JSON 422, not a crash.
      assert cerror!(get_api(ct, "/api/connector/work?wait=%zz"), 422)
    end

    test "a bad query answers the token first, then a 400, in the contract's shape",
         %{ctoken: ct} do
      for path <- ["/api/connector/work?wait=%ff", "/api/connector/work/0?x=%ff"] do
        assert cerror!(get_api(nil, path), 401)
        assert cerror!(get_api("tcc_" <> String.duplicate("1", 43), path), 401)
        assert cerror!(get_api(ct, path), 400)
      end
    end

    test "wait must be a whole number from 0; larger is the limit",
         %{sam: sam, general: g, agent: agent, ctoken: ct} do
      request = request_fixture(sam, g, agent)
      assert json!(take(ct, "99999999999999999999999"), 200)["id"] == request.id

      assert cerror!(take(ct, "abc"), 422) == "wait must be a whole number."
      assert cerror!(take(ct, "1.5"), 422) == "wait must be a whole number."
      assert cerror!(take(ct, "-1"), 422) == "wait must be 0 or more."
      assert cerror!(get_api(ct, "/api/connector/work?wait[]=1"), 422)
    end
  end
end
