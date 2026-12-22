defmodule TechatWeb.Mcp.LifecycleTest do
  use TechatWeb.ApiCase

  import TechatWeb.McpCase
  import ExUnit.CaptureLog

  alias Techat.Accounts.Agents

  @tools ~w(list_rooms read_room read_thread post_message get_file attach_file edit_message delete_message react list_pins pin_message list_members ask_question check_answer withdraw_question search check_mentions get_work cancel_work)

  describe "a legacy client (initialize, then requests)" do
    test "initialize, the initialized notification, ping and tools/list", %{token: token} do
      init = %{
        "jsonrpc" => "2.0",
        "id" => 0,
        "method" => "initialize",
        "params" => %{
          "protocolVersion" => "2025-06-18",
          "capabilities" => %{},
          "clientInfo" => %{"name" => "test", "version" => "1"}
        }
      }

      conn = mcp_raw(token, Jason.encode!(init))
      assert %{"id" => 0, "result" => result} = rpc!(conn, 200)
      assert result["protocolVersion"] == "2025-06-18"
      assert result["capabilities"] == %{"tools" => %{"listChanged" => false}}
      assert result["serverInfo"]["name"] == "techat"
      assert result["instructions"] =~ "You are Claude."
      assert result["instructions"] =~ "check_answer"
      # Stateless: no session is minted.
      assert get_resp_header(conn, "mcp-session-id") == []
      assert get_resp_header(conn, "cache-control") == ["no-store"]

      note = %{"jsonrpc" => "2.0", "method" => "notifications/initialized"}
      conn = mcp_raw(token, Jason.encode!(note), [{"mcp-protocol-version", "2025-06-18"}])
      assert conn.status == 202
      assert conn.resp_body == ""

      assert %{"id" => "p", "result" => %{}} = rpc!(legacy(token, "p", "ping"), 200)

      assert %{"result" => %{"tools" => tools}} = rpc!(legacy(token, 2, "tools/list"), 200)
      assert Enum.map(tools, & &1["name"]) == @tools

      for tool <- tools do
        assert tool["description"] =~ ~r/\w{20,}|\w+ \w+ \w+/
        assert %{"type" => "object", "properties" => %{}} = tool["inputSchema"]
        assert tool["inputSchema"]["additionalProperties"] == false
        assert is_map(tool["annotations"])
      end

      annotations_by_name = Map.new(tools, &{&1["name"], &1["annotations"]})

      for name <-
            ~w(list_rooms read_room read_thread list_pins list_members check_answer search check_mentions get_work) do
        assert annotations_by_name[name] == %{
                 "readOnlyHint" => true,
                 "destructiveHint" => false,
                 "idempotentHint" => true,
                 "openWorldHint" => false
               }
      end

      for name <- ~w(edit_message react pin_message withdraw_question) do
        assert annotations_by_name[name] == %{
                 "readOnlyHint" => false,
                 "destructiveHint" => false,
                 "idempotentHint" => true,
                 "openWorldHint" => false
               }
      end

      assert annotations_by_name["delete_message"] == %{
               "readOnlyHint" => false,
               "destructiveHint" => true,
               "idempotentHint" => true,
               "openWorldHint" => false
             }

      for name <- ~w(post_message ask_question cancel_work) do
        assert annotations_by_name[name] == %{
                 "readOnlyHint" => false,
                 "destructiveHint" => false,
                 "idempotentHint" => false,
                 "openWorldHint" => false
               }
      end
    end

    test "an unknown version gets the newest legacy one; no version header is 2025-03-26",
         %{token: token} do
      init = %{
        "jsonrpc" => "2.0",
        "id" => 1,
        "method" => "initialize",
        "params" => %{"protocolVersion" => "2024-01-01", "capabilities" => %{}}
      }

      assert %{"result" => %{"protocolVersion" => "2025-11-25"}} =
               rpc!(mcp_raw(token, Jason.encode!(init)), 200)

      body = Jason.encode!(%{"jsonrpc" => "2.0", "id" => 2, "method" => "tools/list"})
      assert %{"result" => %{"tools" => [_ | _]}} = rpc!(mcp_raw(token, body), 200)
    end

    test "a session id sent by the client is accepted and ignored", %{token: token} do
      body = Jason.encode!(%{"jsonrpc" => "2.0", "id" => 1, "method" => "tools/list"})
      conn = mcp_raw(token, body, [{"mcp-session-id", "abc"}])
      assert %{"result" => _} = rpc!(conn, 200)
      assert get_resp_header(conn, "mcp-session-id") == []
    end
  end

  describe "a 2026-07-28 client (no handshake)" do
    test "server/discover and tools/list", %{token: token} do
      assert %{"result" => r} = rpc!(modern(token, "d", "server/discover"), 200)
      assert r["resultType"] == "complete"
      assert hd(r["supportedVersions"]) == "2026-07-28"
      assert "2025-06-18" in r["supportedVersions"]
      assert r["capabilities"]["tools"]
      assert r["_meta"]["io.modelcontextprotocol/serverInfo"]["name"] == "techat"
      assert r["ttlMs"] > 0 and r["cacheScope"] == "private"

      assert %{"result" => r} = rpc!(modern(token, 1, "tools/list"), 200)
      assert r["resultType"] == "complete"
      assert Enum.map(r["tools"], & &1["name"]) == @tools

      for tool <- r["tools"] do
        assert %{
                 "readOnlyHint" => ro,
                 "destructiveHint" => dest,
                 "idempotentHint" => idem,
                 "openWorldHint" => false
               } = tool["annotations"]

        assert is_boolean(ro) and is_boolean(dest) and is_boolean(idem)
      end
    end

    test "a tool call carries resultType and serverInfo", %{token: token} do
      conn = modern(token, 1, "tools/call", %{"name" => "list_rooms", "arguments" => %{}})
      assert %{"result" => r} = rpc!(conn, 200)
      assert r["resultType"] == "complete"
      assert r["isError"] == false
      assert r["_meta"]["io.modelcontextprotocol/serverInfo"]
    end

    test "headers must match the body", %{token: token} do
      meta = %{
        "io.modelcontextprotocol/protocolVersion" => "2026-07-28",
        "io.modelcontextprotocol/clientCapabilities" => %{}
      }

      call = %{
        "jsonrpc" => "2.0",
        "id" => 1,
        "method" => "tools/call",
        "params" => %{"name" => "list_rooms", "arguments" => %{}, "_meta" => meta}
      }

      body = Jason.encode!(call)
      v = {"mcp-protocol-version", "2026-07-28"}
      m = {"mcp-method", "tools/call"}

      assert rpc_error!(mcp_raw(token, body, [v, m]), 400, -32020) =~ "Mcp-Name"

      assert rpc_error!(mcp_raw(token, body, [v, m, {"mcp-name", "search"}]), 400, -32020) =~
               "Mcp-Name"

      assert rpc_error!(mcp_raw(token, body, [v, {"mcp-name", "list_rooms"}]), 400, -32020) =~
               "Mcp-Method"

      assert rpc_error!(mcp_raw(token, body, [m, {"mcp-name", "list_rooms"}]), 400, -32020) =~
               "MCP-Protocol-Version"

      # The name may come Base64-encoded.
      encoded = {"mcp-name", "=?base64?" <> Base.encode64("list_rooms") <> "?="}

      assert %{"result" => %{"isError" => false}} =
               rpc!(mcp_raw(token, body, [v, m, encoded]), 200)

      # The capabilities field is required.
      no_caps =
        put_in(
          call,
          ["params", "_meta"],
          Map.delete(meta, "io.modelcontextprotocol/clientCapabilities")
        )

      assert rpc_error!(
               mcp_raw(token, Jason.encode!(no_caps), [v, m, {"mcp-name", "list_rooms"}]),
               400,
               -32602
             ) =~ "clientCapabilities"
    end

    test "an unsupported version lists the supported ones", %{token: token} do
      body = %{
        "jsonrpc" => "2.0",
        "id" => 1,
        "method" => "tools/list",
        "params" => %{"_meta" => %{"io.modelcontextprotocol/protocolVersion" => "1900-01-01"}}
      }

      conn = mcp_raw(token, Jason.encode!(body), [{"mcp-protocol-version", "1900-01-01"}])
      assert %{"error" => %{"code" => -32022, "data" => data}} = rpc!(conn, 400)
      assert data["requested"] == "1900-01-01"
      assert "2026-07-28" in data["supported"]

      plain = Jason.encode!(%{"jsonrpc" => "2.0", "id" => 1, "method" => "tools/list"})
      assert rpc_error!(mcp_raw(token, plain, [{"mcp-protocol-version", "1.0"}]), 400, -32022)
    end

    test "ping is gone in this revision, and an unknown method is a 404", %{token: token} do
      assert rpc_error!(modern(token, 1, "ping"), 404, -32601)
      assert rpc_error!(modern(token, 1, "resources/list"), 404, -32601)
    end
  end

  describe "the token" do
    test "missing, wrong or revoked is 401 before anything is read", %{
      sam: sam,
      agent: agent,
      token: token
    } do
      body = Jason.encode!(%{"jsonrpc" => "2.0", "id" => 1, "method" => "tools/list"})

      assert error!(mcp_raw(nil, body), 401) == "unauthorized"
      assert error!(mcp_raw("tca_" <> String.duplicate("A", 43), body), 401) == "unauthorized"
      # Even a body that is not JSON: the token is checked first.
      assert error!(mcp_raw(nil, "{not json"), 401) == "unauthorized"

      {:ok, _} = Agents.revoke_agent(Scope.for_member(sam), agent.id)
      conn = mcp_raw(token, body)
      assert error!(conn, 401) == "unauthorized"
      assert get_resp_header(conn, "www-authenticate") == [~s(Bearer realm="techat")]
    end

    test "never reaches the log", %{token: token} do
      Logger.put_module_level(Phoenix.Logger, :debug)
      previous = Logger.level()
      Logger.configure(level: :debug)

      on_exit(fn ->
        Logger.configure(level: previous)
        Logger.delete_module_level(Phoenix.Logger)
      end)

      log =
        capture_log([level: :debug], fn ->
          legacy(token, 1, "tools/list")
          call_tool(token, "post_message", %{"room" => "general", "body" => "Logged?"})
          mcp_raw(nil, Jason.encode!(%{"token" => token}))
        end)

      assert log =~ "/mcp"
      "tca_" <> secret = token
      refute log =~ secret
    end

    test "requests count against the token's limits", %{token: token} do
      Application.put_env(:techat, Techat.Accounts.AgentLimiter, posts_per_minute: 1)
      on_exit(fn -> Application.delete_env(:techat, Techat.Accounts.AgentLimiter) end)

      args = %{"room" => "general", "body" => "One"}
      assert %{"isError" => false} = call_tool(token, "post_message", args)

      conn = legacy(token, 2, "tools/call", %{"name" => "post_message", "arguments" => args})
      assert rpc_error!(conn, 429, -32600) =~ "limit"
      assert [_] = get_resp_header(conn, "retry-after")

      # Reads are counted apart from writes.
      assert %{"isError" => false} = call_tool(token, "list_rooms", %{})
    end
  end

  describe "the transport" do
    test "GET and DELETE are 405, with or without a token", %{token: token} do
      for method <- [:get, :delete, :put] do
        conn = token |> api_conn() |> dispatch(TechatWeb.Endpoint, method, "/mcp")
        assert rpc_error!(conn, 405, -32600)
        assert get_resp_header(conn, "allow") == ["POST"]
        conn = nil |> api_conn() |> dispatch(TechatWeb.Endpoint, method, "/mcp")
        assert conn.status == 405
      end
    end

    test "a foreign Origin is refused; the app's own is allowed", %{token: token} do
      body = Jason.encode!(%{"jsonrpc" => "2.0", "id" => 1, "method" => "tools/list"})

      for origin <- ["https://evil.example", "null", "http://localhost.evil.example", "file://"] do
        conn = mcp_raw(token, body, [{"origin", origin}])
        assert %{"error" => %{"code" => -32600}, "id" => nil} = rpc!(conn, 403)
      end

      # Refused before the token is looked at.
      assert rpc!(mcp_raw(nil, body, [{"origin", "https://evil.example"}]), 403)

      own = "http://" <> TechatWeb.Endpoint.host() <> ":4000"
      assert %{"result" => _} = rpc!(mcp_raw(token, body, [{"origin", own}]), 200)
    end

    test "the Origin's scheme and port count too, with the socket's loopback spellings",
         %{token: token} do
      body = Jason.encode!(%{"jsonrpc" => "2.0", "id" => 1, "method" => "tools/list"})

      # The test endpoint's public address is http://localhost:4000.
      for origin <- ["http://localhost:4000", "http://127.0.0.1:4000", "http://[::1]:4000"] do
        assert %{"result" => _} = rpc!(mcp_raw(token, body, [{"origin", origin}]), 200)
      end

      for origin <- [
            "http://localhost:4001",
            "https://localhost:4000",
            "http://localhost",
            "http://127.0.0.1:9999",
            "http://10.0.0.1:4000"
          ] do
        assert %{"error" => %{"code" => -32600}} =
                 rpc!(mcp_raw(token, body, [{"origin", origin}]), 403)
      end
    end
  end
end
