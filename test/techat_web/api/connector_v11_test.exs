defmodule TechatWeb.Api.ConnectorV11Test do
  # The connector contract's v1.1 additions (docs/CONNECTOR-API.md):
  # X-Connector-Machine, POST .../progress and GET /work?agent_ids=, and
  # that a v1.0 connector sending none of them is served as before.
  use TechatWeb.ApiCase

  import Ecto.Query
  import Phoenix.LiveViewTest
  alias Techat.{Repo, Work}
  alias Techat.Work.{Connector, Request}

  setup %{sam: sam, general: g} do
    {connector, ctoken} = connector_fixture(sam)
    {other, _} = agent_fixture(sam, %{name: "Codex", rooms: [g]})
    %{connector: connector, ctoken: ctoken, other: other}
  end

  defp take(token, query, headers \\ []) do
    token
    |> api_conn(headers)
    |> Phoenix.ConnTest.dispatch(TechatWeb.Endpoint, :get, "/api/connector/work?" <> query)
  end

  defp report(token, id, action, body, headers \\ []),
    do: post_json(token, "/api/connector/work/#{id}/#{action}", body, headers)

  defp cerror!(conn, status) do
    assert %{"error" => message} = json!(conn, status)
    assert is_binary(message)
    message
  end

  defp machine_of(%Connector{id: id}), do: Repo.get!(Connector, id).machine

  # Takes and starts the request, returning its claim.
  defp start!(ct, request, headers \\ []) do
    work = json!(take(ct, "wait=0&agent_ids=#{request.agent_id}", headers), 200)
    assert work["id"] == request.id
    json!(report(ct, request.id, "started", %{claim: work["claim"]}, headers), 200)
    work["claim"]
  end

  describe "X-Connector-Machine" do
    test "is recorded on the connector, shown on each request it takes, and on the profile",
         %{sam: sam, general: g, agent: agent, connector: c, ctoken: ct} do
      request = request_fixture(sam, g, agent)

      work = json!(take(ct, "wait=0", [{"x-connector-machine", "  omarchy  "}]), 200)
      assert machine_of(c) == "omarchy"
      assert work["machine"] == "omarchy"
      assert work["progress"] == nil

      json!(report(ct, request.id, "started", %{claim: work["claim"]}), 200)

      read = json!(get_api(ct, "/api/connector/work/#{request.id}"), 200)
      assert read["machine"] == "omarchy"

      text =
        TechatWeb.WorkComponents.state_text(
          Work.Queue.load(request.id),
          DateTime.utc_now(:second),
          "Etc/UTC"
        )

      assert text == "started on omarchy"
    end

    test "Cairn's X-Cairn-Machine is read too; X-Connector-Machine wins",
         %{connector: c, ctoken: ct} do
      assert take(ct, "wait=0", [{"x-cairn-machine", "studio"}]).status == 204
      assert machine_of(c) == "studio"

      take(ct, "wait=0", [{"x-cairn-machine", "studio"}, {"x-connector-machine", "laptop"}])
      assert machine_of(c) == "laptop"
    end

    test "a change of machine is written at once, not after the 15-second touch",
         %{connector: c, ctoken: ct} do
      take(ct, "wait=0", [{"x-connector-machine", "one"}])
      take(ct, "wait=0", [{"x-connector-machine", "two"}])
      assert machine_of(c) == "two"
    end

    test "missing, empty, control characters or too long: ignored, never refused",
         %{connector: c, ctoken: ct} do
      take(ct, "wait=0", [{"x-connector-machine", "first"}])

      for bad <- [
            "",
            "   ",
            "bad\u0007bell",
            "tab\tbed",
            "zero\u200Bwidth",
            String.duplicate("x", 300)
          ] do
        assert take(ct, "wait=0", [{"x-connector-machine", bad}]).status == 204
        assert machine_of(c) == "first"
      end

      # Without the header (a v1.0 connector): unchanged.
      assert take(ct, "wait=0").status == 204
      assert machine_of(c) == "first"
    end

    test "a long name is cut to 64 characters", %{connector: c, ctoken: ct} do
      take(ct, "wait=0", [{"x-connector-machine", String.duplicate("é", 100)}])
      assert machine_of(c) == String.duplicate("é", 64)
    end

    test "every authenticated answer names the v1.1 features", %{ctoken: ct} do
      conn = take(ct, "wait=0")

      assert get_resp_header(conn, "x-connector-features") == [
               "agent_ids, progress, machine, progress_interval"
             ]

      assert get_resp_header(take("tcc_nope", "wait=0"), "x-connector-features") == []
    end

    test "Connectors and tokens shows where a connector checked in from",
         %{sam: sam, ctoken: ct} do
      take(ct, "wait=0", [{"x-connector-machine", "omarchy"}])
      conn = sign_in_member(Phoenix.ConnTest.build_conn(), sam)
      {:ok, _view, html} = live(conn, ~p"/settings/tokens")
      assert html =~ "from omarchy"
    end
  end

  describe "POST /api/connector/work/:id/progress" do
    test "201 with the line kept; the request shows it and its heartbeat",
         %{sam: sam, general: g, agent: agent, ctoken: ct} do
      request = request_fixture(sam, g, agent)
      claim = start!(ct, request, [{"x-connector-machine", "omarchy"}])

      body =
        json!(
          report(ct, request.id, "progress", %{
            claim: claim,
            message: "Running tests",
            kind: "tool"
          }),
          201
        )

      assert %{"work_id" => id, "kind" => "tool", "message" => "Running tests", "at" => at} = body
      assert id == request.id
      assert {:ok, _, 0} = DateTime.from_iso8601(at)

      stored = Repo.get!(Request, request.id)
      assert stored.progress == "Running tests"
      assert stored.progress_kind == "tool"
      assert stored.progress_at

      read = json!(get_api(ct, "/api/connector/work/#{request.id}"), 200)
      assert read["progress"]["message"] == "Running tests"
      assert read["status"] == "started"

      text =
        TechatWeb.WorkComponents.state_text(
          Work.Queue.load(request.id),
          DateTime.utc_now(:second),
          "Etc/UTC"
        )

      assert text == "started on omarchy: Running tests"
    end

    test "kind defaults to info; the next line replaces the last",
         %{sam: sam, general: g, agent: agent, ctoken: ct} do
      request = request_fixture(sam, g, agent)
      claim = start!(ct, request)
      json!(report(ct, request.id, "progress", %{claim: claim, message: "one"}), 201)
      body = json!(report(ct, request.id, "progress", %{claim: claim, message: "two"}), 201)
      assert body["kind"] == "info"
      assert Repo.get!(Request, request.id).progress == "two"
    end

    test "bounded: one line, cut at 200 characters",
         %{sam: sam, general: g, agent: agent, ctoken: ct} do
      request = request_fixture(sam, g, agent)
      claim = start!(ct, request)

      body =
        json!(
          report(ct, request.id, "progress", %{
            claim: claim,
            message: "  line one\r\n\tline\u0000two  " <> String.duplicate("a", 500)
          }),
          201
        )

      assert String.starts_with?(body["message"], "line one line two ")
      assert String.length(body["message"]) == 200
      refute body["message"] =~ ~r/[\r\n\t\x00]/
    end

    test "a request not started is 409 with the request; the line is not kept",
         %{sam: sam, general: g, agent: agent, ctoken: ct} do
      request = request_fixture(sam, g, agent)
      work = json!(take(ct, "wait=0"), 200)
      body = json!(report(ct, request.id, "progress", %{claim: work["claim"], message: "x"}), 409)
      assert body["work"]["status"] == "queued"
      assert Repo.get!(Request, request.id).progress == nil
    end

    test "a wrong claim or a finished request is 409",
         %{sam: sam, general: g, agent: agent, ctoken: ct} do
      request = request_fixture(sam, g, agent)
      claim = start!(ct, request)

      assert cerror!(report(ct, request.id, "progress", %{claim: "nope", message: "x"}), 409) =~
               "claim"

      json!(report(ct, request.id, "finished", %{claim: claim, exit_status: 0}), 200)
      body = json!(report(ct, request.id, "progress", %{claim: claim, message: "x"}), 409)
      assert body["work"]["status"] == "finished"
    end

    test "a request cancelled while it runs reads cancelled in the 409",
         %{sam: sam, general: g, agent: agent, ctoken: ct} do
      request = request_fixture(sam, g, agent)
      claim = start!(ct, request)
      {:ok, _} = Work.cancel(Scope.for_member(sam), request.id)
      body = json!(report(ct, request.id, "progress", %{claim: claim, message: "x"}), 409)
      assert body["work"]["status"] == "cancelled"
    end

    test "422 for a missing claim, a missing or blank message, an unknown kind",
         %{sam: sam, general: g, agent: agent, ctoken: ct} do
      request = request_fixture(sam, g, agent)
      claim = start!(ct, request)
      path = "progress"

      assert cerror!(report(ct, request.id, path, %{message: "x"}), 422) == "claim is required."
      assert cerror!(report(ct, request.id, path, %{claim: claim}), 422) == "message is required."

      assert cerror!(report(ct, request.id, path, %{claim: claim, message: " \n\t "}), 422) =~
               "words"

      assert cerror!(report(ct, request.id, path, %{claim: claim, message: 5}), 422) ==
               "message must be text."

      assert cerror!(
               report(ct, request.id, path, %{claim: claim, message: "x", kind: "debug"}),
               422
             ) =~
               "kind must be one of"
    end

    test "401 without a valid connector token; 404 for someone else's or a missing request",
         %{owner: owner, sam: sam, general: g, agent: agent, ctoken: ct, token: agent_token} do
      request = request_fixture(sam, g, agent)
      claim = start!(ct, request)
      body = %{claim: claim, message: "x"}

      assert cerror!(report(nil, request.id, "progress", body), 401)
      assert cerror!(report(agent_token, request.id, "progress", body), 401)

      {_c, olive_ct} = connector_fixture(owner)
      assert cerror!(report(olive_ct, request.id, "progress", body), 404)
      assert cerror!(report(olive_ct, request.id, "progress", %{}), 404)
      assert cerror!(report(ct, 0, "progress", body), 404)
      assert Repo.get!(Request, request.id).progress == nil
    end
  end

  describe "GET /api/connector/work?agent_ids=" do
    test "a busy agent's older work never holds back a free agent's",
         %{sam: sam, general: g, agent: agent, other: other, ctoken: ct} do
      # Claude is busy; its next request is the oldest in the queue.
      running = request_fixture(sam, g, agent)
      start!(ct, running)
      blocked = request_fixture(sam, g, agent)
      free = request_fixture(sam, g, other)

      work = json!(take(ct, "wait=0&agent_ids=#{other.id}"), 200)
      assert work["id"] == free.id
      assert work["agent"]["id"] == other.id

      # Nothing left for Codex; Claude's request is still queued, not handed out.
      assert take(ct, "wait=0&agent_ids=#{other.id}").status == 204
      assert %{status: "queued", handed_out_at: nil} = Repo.get!(Request, blocked.id)

      # Without the filter (a v1.0 connector), the oldest is handed out as before.
      assert json!(take(ct, "wait=0"), 200)["id"] == blocked.id
    end

    test "a waiting take with a filter wakes only for its agents' work",
         %{sam: sam, general: g, agent: agent, other: other, ctoken: ct} do
      waiter = Task.async(fn -> take(ct, "wait=3&agent_ids=#{other.id}") end)
      assert_waiting(waiter, {Techat.Work.Queue, :take_until, 3})
      claude = request_fixture(sam, g, agent)
      assert_waiting(waiter, {Techat.Work.Queue, :take_until, 3})
      codex = request_fixture(sam, g, other)

      assert json!(Task.await(waiter, 5_000), 200)["id"] == codex.id
      assert %{handed_out_at: nil} = Repo.get!(Request, claude.id)
    end

    test "several ids, repeats and ids of agents not the person's are fine",
         %{owner: owner, sam: sam, general: g, agent: agent, other: other, ctoken: ct} do
      {olive_agent, _} = agent_fixture(owner, %{name: "Olive's", rooms: [g]})
      theirs = request_fixture(owner, g, olive_agent)
      mine = request_fixture(sam, g, agent)

      ids = Enum.join([olive_agent.id, other.id, agent.id, agent.id], ",")
      assert json!(take(ct, "wait=0&agent_ids=#{ids}"), 200)["id"] == mine.id
      assert take(ct, "wait=0&agent_ids=#{ids}").status == 204
      assert %{handed_out_at: nil} = Repo.get!(Request, theirs.id)
    end

    test "422 for anything that is not ids separated by commas, or too many", %{ctoken: ct} do
      for bad <- ["", "1,", ",1", "a", "1;2", "-1", "1,,2", "1%202", String.duplicate("9", 19)] do
        assert cerror!(take(ct, "wait=0&agent_ids=#{bad}"), 422) =~ "agent_ids must be",
               "expected 422 for #{inspect(bad)}"
      end

      many = Enum.map_join(1..101, ",", &Integer.to_string/1)
      assert cerror!(take(ct, "wait=0&agent_ids=#{many}"), 422) =~ "at most 100"
      assert cerror!(take(ct, "wait=0&agent_ids[]=1"), 422) =~ "agent_ids must be"
    end

    test "the wait is still validated first", %{ctoken: ct} do
      assert cerror!(take(ct, "wait=x&agent_ids=1"), 422) == "wait must be a whole number."
    end
  end

  describe "POST /api/connector/work/:id/started with progress_interval_seconds" do
    test "is stored on the request and shown with it",
         %{sam: sam, general: g, agent: agent, ctoken: ct} do
      request = request_fixture(sam, g, agent)
      work = json!(take(ct, "wait=0"), 200)
      assert work["progress_interval_seconds"] == nil

      body = %{claim: work["claim"], progress_interval_seconds: 120}
      started = json!(report(ct, request.id, "started", body), 200)
      assert started["progress_interval_seconds"] == 120
      assert Repo.get!(Request, request.id).progress_interval_seconds == 120

      assert json!(get_api(ct, "/api/connector/work/#{request.id}"), 200)[
               "progress_interval_seconds"
             ] == 120
    end

    test "takes 10 to 3600 seconds and null; anything else is a 422 and starts nothing",
         %{sam: sam, general: g, agent: agent, ctoken: ct} do
      request = request_fixture(sam, g, agent)
      work = json!(take(ct, "wait=0"), 200)
      message = "progress_interval_seconds must be a whole number from 10 to 3600."

      for bad <- [9, 0, -60, 3601, 1_000_000_000_000, 60.0, 60.5, "60", true, [60], %{}] do
        body = %{claim: work["claim"], progress_interval_seconds: bad}
        assert cerror!(report(ct, request.id, "started", body), 422) == message
        assert Repo.get!(Request, request.id).status == "queued"
      end

      body = %{claim: work["claim"], progress_interval_seconds: 3600}

      assert json!(report(ct, request.id, "started", body), 200)["progress_interval_seconds"] ==
               3600

      for ok <- [10, nil] do
        other = request_fixture(sam, g, agent)
        work = json!(take(ct, "wait=0"), 200)
        assert work["id"] == other.id
        body = %{claim: work["claim"], progress_interval_seconds: ok}

        assert json!(report(ct, other.id, "started", body), 200)["progress_interval_seconds"] ==
                 ok
      end
    end

    test "on a request this connector may not see is a 404, not a 422",
         %{ctoken: ct} do
      body = %{claim: "x", progress_interval_seconds: 1}
      assert %{"error" => _} = json!(report(ct, 999_999, "started", body), 404)
    end
  end

  describe "a v1.0 connector" do
    test "no machine, no filter, no progress: the whole path as before",
         %{sam: sam, general: g, agent: agent, connector: c, ctoken: ct} do
      request = request_fixture(sam, g, agent)
      work = json!(take(ct, "wait=0"), 200)
      assert work["machine"] == nil
      json!(report(ct, request.id, "started", %{claim: work["claim"]}), 200)

      done =
        json!(report(ct, request.id, "finished", %{claim: work["claim"], exit_status: 0}), 200)

      assert done["status"] == "finished"
      assert done["progress"] == nil
      assert machine_of(c) == nil

      assert TechatWeb.WorkComponents.state_text(
               %{Work.Queue.load(request.id) | status: "started"},
               DateTime.utc_now(:second),
               "Etc/UTC"
             ) ==
               "started"
    end

    test "a hand-out that expires back to the queue forgets its machine",
         %{sam: sam, general: g, agent: agent, ctoken: ct} do
      request = request_fixture(sam, g, agent)
      json!(take(ct, "wait=0", [{"x-connector-machine", "omarchy"}]), 200)
      at = DateTime.add(DateTime.utc_now(:second), -121)
      Repo.update_all(from(r in Request, where: r.id == ^request.id), set: [handed_out_at: at])
      Work.sweep()
      assert %{handed_out_at: nil, machine: nil} = Repo.get!(Request, request.id)
    end
  end
end
