defmodule TechatWeb.Api.DiscoveryTest do
  use TechatWeb.ApiCase

  describe "public agent discovery (/llms.txt and /.well-known/techat.json)" do
    test "serves /llms.txt and /.well-known/techat.json with zero PII when enabled", %{
      owner: owner,
      sam: sam,
      general: general,
      agent: agent
    } do
      secret_room = room_fixture(owner, %{"name" => "Top Secret Room", "kind" => "private"})
      _msg = message_fixture(sam, general, "Confidential needle 987654")

      llms = get(build_conn(), "/llms.txt")
      assert llms.status == 200
      assert [ct | _] = get_resp_header(llms, "content-type")
      assert ct =~ "text/plain"
      assert get_resp_header(llms, "cache-control") == ["no-cache"]
      assert llms.resp_body =~ "# techat"
      assert llms.resp_body =~ "/.well-known/techat.json"
      assert llms.resp_body =~ "/api/openapi.json"
      assert llms.resp_body =~ "/api/skill.md"
      assert llms.resp_body =~ "/mcp"
      assert llms.resp_body =~ "17 tools"
      assert llms.resp_body =~ "tca_"
      assert llms.resp_body =~ "tcp_"

      well_known = get(build_conn(), "/.well-known/techat.json")
      body = json!(well_known, 200)
      assert get_resp_header(well_known, "cache-control") == ["no-cache"]
      assert body["name"] == "techat"
      assert is_binary(body["version"]) and body["version"] != ""
      assert body["url"] == TechatWeb.Endpoint.url()
      assert body["endpoints"]["api"] == "/api"
      assert body["endpoints"]["mcp"] == "/mcp"
      assert body["endpoints"]["openapi"] == "/api/openapi.json"
      assert body["endpoints"]["skill"] == "/api/skill.md"
      assert body["endpoints"]["llms"] == "/llms.txt"
      assert body["auth"]["scheme"] == "bearer"
      assert body["auth"]["token_prefixes"] == %{"agent" => "tca_", "personal" => "tcp_"}
      assert body["auth"]["personal_scopes"] == ["read", "write", "admin", "start_agents"]
      assert "message.updated" in body["webhooks"]["outbound_events"]
      assert "message.deleted" in body["webhooks"]["outbound_events"]
      assert "inst_" <> _ = body["instance_id"]
      assert body["mcp"]["transport"] == "streamable-http"
      assert "2026-07-28" in body["mcp"]["protocol_versions"]

      # Zero PII: neither public endpoint leaks members, emails, rooms, agents, or messages.
      for text <- [llms.resp_body, well_known.resp_body] do
        refute text =~ owner.name
        refute text =~ owner.email
        refute text =~ sam.name
        refute text =~ sam.email
        refute text =~ agent.name
        refute text =~ secret_room.name
        refute text =~ secret_room.slug
        refute text =~ "Confidential needle 987654"
      end
    end

    test "returns 404 for both public endpoints when disabled via config" do
      previous = Application.get_env(:techat, :agent_discovery, true)
      Application.put_env(:techat, :agent_discovery, false)
      on_exit(fn -> Application.put_env(:techat, :agent_discovery, previous) end)

      llms = get(build_conn(), "/llms.txt")
      assert llms.status == 404

      well_known = get(build_conn(), "/.well-known/techat.json")
      assert error!(well_known, 404) == "not_found"
    end
  end

  describe "authenticated OpenAPI 3.1 (/api/openapi.json)" do
    test "requires bearer authentication (never a browser session)", %{sam: sam} do
      conn = get_api(nil, "/api/openapi.json")
      assert error!(conn, 401) == "unauthorized"
      assert get_resp_header(conn, "www-authenticate") == [~s(Bearer realm="techat")]

      conn = get_api("tca_" <> String.duplicate("A", 43), "/api/openapi.json")
      assert error!(conn, 401) == "unauthorized"

      conn = build_conn() |> sign_in_member(sam) |> get("/api/openapi.json")
      assert error!(conn, 401) == "unauthorized"
    end

    test "serves a valid OpenAPI 3.1.0 schema for agent tokens and read-scoped PATs", %{
      token: agent_token,
      sam: sam
    } do
      {_, read_pat} = pat_fixture(sam, ["read"])
      {_, write_only_pat} = pat_fixture(sam, ["write"], "Write only")

      for token <- [agent_token, read_pat] do
        conn = get_api(token, "/api/openapi.json")
        spec = json!(conn, 200)
        assert get_resp_header(conn, "cache-control") == ["no-store"]
        assert spec["openapi"] == "3.1.0"
        assert spec["info"]["title"] == "techat API"
        assert is_binary(spec["info"]["version"]) and spec["info"]["version"] != ""
        assert spec["servers"] == [%{"url" => TechatWeb.Endpoint.url()}]

        bearer = spec["components"]["securitySchemes"]["bearerAuth"]
        assert bearer["type"] == "http"
        assert bearer["scheme"] == "bearer"
        assert bearer["description"] =~ "tca_"
        assert bearer["description"] =~ "tcp_"

        for path <- [
              "/api/openapi.json",
              "/api/skill.md",
              "/api/rooms",
              "/api/rooms/{room}/pins",
              "/api/rooms/{room}/members",
              "/api/rooms/{room}/messages",
              "/api/messages/{id}",
              "/api/messages/{id}/reactions/{key}",
              "/api/messages/{id}/pin",
              "/api/v1/messages/{id}",
              "/api/v1/rooms/{room}/questions",
              "/api/messages/{id}/thread",
              "/api/rooms/{room}/questions",
              "/api/questions/{id}",
              "/api/questions/{id}/withdraw",
              "/api/search",
              "/api/mentions",
              "/api/messages/{id}/work",
              "/api/work/{id}",
              "/api/work/{id}/cancel"
            ] do
          assert Map.has_key?(spec["paths"], path), "missing OpenAPI path #{path}"
        end

        # Every /api route in the router (except link, connector, and catch-all) is in OpenAPI.
        router_ops =
          for route <- TechatWeb.Router.__routes__(),
              String.starts_with?(route.path, "/api/"),
              not String.starts_with?(route.path, "/api/link/"),
              not String.starts_with?(route.path, "/api/connector/"),
              route.path != "/api/*path" do
            openapi_path = Regex.replace(~r/:([a-z_]+)/, route.path, "{\\1}")
            {openapi_path, Atom.to_string(route.verb)}
          end

        for {path, method} <- router_ops do
          assert get_in(spec, ["paths", path, method]),
                 "router route #{String.upcase(method)} #{path} is missing from OpenAPI"
        end
      end

      assert error!(get_api(write_only_pat, "/api/openapi.json"), 403) == "insufficient_scope"
    end

    test "remains available when public agent discovery is disabled", %{token: token} do
      previous = Application.get_env(:techat, :agent_discovery, true)
      Application.put_env(:techat, :agent_discovery, false)
      on_exit(fn -> Application.put_env(:techat, :agent_discovery, previous) end)

      assert %{"openapi" => "3.1.0"} = json!(get_api(token, "/api/openapi.json"), 200)
    end
  end

  describe "authenticated agent skill doc (/api/skill.md)" do
    test "requires bearer authentication (never a browser session)", %{sam: sam} do
      conn = get_api(nil, "/api/skill.md")
      assert error!(conn, 401) == "unauthorized"
      assert get_resp_header(conn, "www-authenticate") == [~s(Bearer realm="techat")]

      conn = build_conn() |> sign_in_member(sam) |> get("/api/skill.md")
      assert error!(conn, 401) == "unauthorized"
    end

    test "serves Markdown onboarding snippets for all clients and enforces read scope", %{
      token: agent_token,
      sam: sam
    } do
      {_, read_pat} = pat_fixture(sam, ["read"])
      {_, write_only_pat} = pat_fixture(sam, ["write"], "Write only")

      for token <- [agent_token, read_pat] do
        conn = get_api(token, "/api/skill.md")
        assert conn.status == 200
        assert [ct | _] = get_resp_header(conn, "content-type")
        assert ct =~ "text/markdown"
        assert get_resp_header(conn, "cache-control") == ["no-store"]

        body = conn.resp_body
        assert body =~ TechatWeb.Endpoint.url()
        assert body =~ "Claude Code"
        assert body =~ "Codex"
        assert body =~ "Antigravity"
        assert body =~ "Cursor"
        assert body =~ "Generic MCP Client"
        assert body =~ "/mcp"
        assert body =~ "/api/openapi.json"
        assert body =~ "message.updated"
        assert body =~ "message.deleted"
        # Never echoes the caller's secret token back in the doc.
        refute body =~ token
      end

      assert error!(get_api(write_only_pat, "/api/skill.md"), 403) == "insufficient_scope"
    end
  end
end
