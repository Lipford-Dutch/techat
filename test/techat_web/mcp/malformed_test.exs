defmodule TechatWeb.Mcp.MalformedTest do
  use TechatWeb.ApiCase

  import TechatWeb.McpCase

  @list Jason.encode!(%{"jsonrpc" => "2.0", "id" => 1, "method" => "tools/list"})

  test "a body that is not JSON is a parse error", %{token: token} do
    for body <- ["{not json", "", "\"tools/list", <<0xFF, 0xFE>>, "{\"a\":\u0000}"] do
      assert %{"id" => nil, "error" => %{"code" => -32700}} = rpc!(mcp_raw(token, body), 400)
    end
  end

  test "a batch is refused", %{token: token} do
    assert rpc_error!(mcp_raw(token, "[#{@list}, #{@list}]"), 400, -32600) =~ "batches"
    assert rpc_error!(mcp_raw(token, "[]"), 400, -32600)
  end

  test "anything but one JSON-RPC 2.0 request object is an invalid request", %{token: token} do
    for body <- [
          ~s("tools/list"),
          ~s(42),
          ~s(null),
          ~s({}),
          ~s({"jsonrpc": "1.0", "id": 1, "method": "tools/list"}),
          ~s({"id": 1, "method": "tools/list"}),
          ~s({"jsonrpc": "2.0", "id": 1, "method": 5}),
          ~s({"jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": [1]}),
          ~s({"jsonrpc": "2.0", "id": null, "method": "tools/list"}),
          ~s({"jsonrpc": "2.0", "id": {"a": 1}, "method": "tools/list"}),
          ~s({"jsonrpc": "2.0", "id": 1.5, "method": "tools/list"}),
          ~s({"jsonrpc": "2.0", "result": {}, "id": 1})
        ] do
      assert %{"id" => nil} = rpc!(mcp_raw(token, body), 400)
      assert rpc_error!(mcp_raw(token, body), 400, -32600)
    end
  end

  test "a request with no id is refused unless it is a notification", %{token: token} do
    body = ~s({"jsonrpc": "2.0", "method": "tools/list"})
    assert rpc_error!(mcp_raw(token, body), 400, -32600) =~ "needs an id"

    note = ~s({"jsonrpc": "2.0", "method": "notifications/cancelled", "params": {"requestId": 1}})
    assert mcp_raw(token, note).status == 202
  end

  test "a _meta that is not an object is invalid params, in every era", %{token: token} do
    for meta <- ["bad", [], [1], ["a"], 7, 1.5, true, false],
        method <- ["tools/list", "tools/call", "initialize", "server/discover", "nope"] do
      body = %{"jsonrpc" => "2.0", "id" => 9, "method" => method, "params" => %{"_meta" => meta}}
      body = Jason.encode!(body)

      for {version, status} <- [{nil, 200}, {"2025-11-25", 200}, {"2026-07-28", 400}] do
        headers = if version, do: [{"mcp-protocol-version", version}], else: []
        conn = mcp_raw(token, body, headers)
        assert %{"id" => 9} = rpc!(conn, status)
        assert rpc_error!(conn, status, -32602) =~ "_meta must be an object"
      end
    end

    # None at all is fine.
    body = ~s({"jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": {"_meta": null}})
    assert %{"result" => _} = rpc!(mcp_raw(token, body), 200)
  end

  test "an unknown method or tool", %{token: token} do
    assert rpc_error!(legacy(token, 1, "resources/list"), 200, -32601) =~ "resources/list"

    conn = legacy(token, 1, "tools/call", %{"name" => "rm_rf", "arguments" => %{}})
    assert rpc_error!(conn, 200, -32602) =~ "Unknown tool"

    conn = legacy(token, 1, "tools/call", %{"name" => 7})
    assert rpc_error!(conn, 200, -32602)
  end

  test "wrong argument types are tool errors that say what to send", %{token: token} do
    cases = [
      {"read_room", %{}, "room is required"},
      {"read_room", %{"room" => 5}, "room has the wrong type: send a string"},
      {"read_room", %{"room" => "general", "limit" => "20"}, "limit has the wrong type"},
      {"read_room", %{"room" => "general", "limit" => 500},
       "limit must be a whole number from 1 to 100"},
      {"read_room", %{"room" => "general", "before" => -3}, "before must be an id"},
      {"read_room", %{"room" => "general", "before" => 1.5}, "before has the wrong type"},
      {"read_room", %{"room" => "general", "before" => 10_000_000_000_000_000_000},
       "before must be an id"},
      {"read_room", %{"room" => "general", "nope" => 1}, "Unknown argument \"nope\""},
      {"read_thread", %{"message_id" => "abc"}, "message_id must be an id"},
      {"read_thread", %{"message_id" => 1.5}, "message_id has the wrong type"},
      {"post_message", %{"room" => "general"}, "body is required"},
      {"post_message", %{"room" => "general", "body" => ["x"]}, "body has the wrong type"},
      {"post_message", %{"room" => "general", "body" => %{"text" => "x"}},
       "body has the wrong type"},
      {"post_message", %{"room" => "general", "body" => "a\u0000b"}, "null character"},
      {"post_message", %{"room" => "gen\u0000eral", "body" => "x"}, "null character"},
      {"ask_question", %{"room" => "general", "body" => "x", "to" => true},
       "to has the wrong type"},
      {"ask_question", %{"room" => "general", "body" => "x", "to" => -1},
       "to must be a member id"},
      {"check_answer", %{"question_id" => "07"}, "question_id must be an id"},
      {"search", %{"query" => nil}, "query is required"},
      {"search", %{"query" => "x", "page" => 0}, "page must be a whole number from 1 to 500"}
    ]

    for {tool, args, expected} <- cases do
      text = token |> call_tool(tool, args) |> tool_error!()
      assert text =~ expected, "#{tool} #{inspect(args)}: #{text}"
    end

    # null arguments are no arguments.
    conn = legacy(token, 1, "tools/call", %{"name" => "list_rooms", "arguments" => nil})
    assert %{"result" => %{"isError" => false}} = rpc!(conn, 200)

    conn = legacy(token, 1, "tools/call", %{"name" => "read_room", "arguments" => [1]})
    assert %{"result" => %{"isError" => true}} = rpc!(conn, 200)
  end

  test "a body over 64 KB is refused before it is read", %{token: token} do
    big =
      Jason.encode!(%{
        "jsonrpc" => "2.0",
        "id" => 1,
        "method" => "tools/call",
        "params" => %{
          "name" => "post_message",
          "arguments" => %{"room" => "general", "body" => String.duplicate("x", 66_000)}
        }
      })

    assert rpc_error!(mcp_raw(token, big), 413, -32600) =~ "64 KB"
  end

  test "nothing answers HTML, even when asked for", %{token: token} do
    conn = mcp_raw(token, "{nope", [{"accept", "text/html"}])
    assert rpc!(conn, 400)
  end
end
