defmodule TechatWeb.McpCase do
  @moduledoc """
  Helpers for MCP tests, which `use TechatWeb.ApiCase` for its people,
  agent and room and import these to speak to `POST /mcp` as an MCP
  client would.
  """
  import ExUnit.Assertions

  @modern "2026-07-28"

  @doc "Posts a raw body to /mcp with the token and any extra headers."
  def mcp_raw(token, body, headers \\ []) do
    token
    |> TechatWeb.ApiCase.api_conn([
      {"content-type", "application/json"},
      {"accept", "application/json, text/event-stream"} | headers
    ])
    |> Phoenix.ConnTest.dispatch(TechatWeb.Endpoint, :post, "/mcp", body)
  end

  @doc "A legacy-era request (2025-11-25), as a client after `initialize` sends it."
  def legacy(token, id, method, params \\ %{}) do
    body = %{"jsonrpc" => "2.0", "id" => id, "method" => method, "params" => params}
    mcp_raw(token, Jason.encode!(body), [{"mcp-protocol-version", "2025-11-25"}])
  end

  @doc "A 2026-07-28 request, with its `_meta` and the headers that mirror the body."
  def modern(token, id, method, params \\ %{}) do
    meta = %{
      "io.modelcontextprotocol/protocolVersion" => @modern,
      "io.modelcontextprotocol/clientCapabilities" => %{},
      "io.modelcontextprotocol/clientInfo" => %{"name" => "test", "version" => "1"}
    }

    body = %{
      "jsonrpc" => "2.0",
      "id" => id,
      "method" => method,
      "params" => Map.put(params, "_meta", meta)
    }

    headers =
      [{"mcp-protocol-version", @modern}, {"mcp-method", method}] ++
        if params["name"], do: [{"mcp-name", params["name"]}], else: []

    mcp_raw(token, Jason.encode!(body), headers)
  end

  @doc "Calls a tool (legacy era) and returns the result map."
  def call_tool(token, name, args) do
    conn = legacy(token, 1, "tools/call", %{"name" => name, "arguments" => args})
    %{"result" => result} = rpc!(conn, 200)
    result
  end

  @doc "A successful tool result: its text and structured content."
  def tool_ok!(result) do
    assert %{"content" => [%{"type" => "text", "text" => text}], "isError" => false} = result
    {text, result["structuredContent"]}
  end

  @doc "A tool error's text."
  def tool_error!(result) do
    assert %{"content" => [%{"type" => "text", "text" => text}], "isError" => true} = result
    refute Map.has_key?(result, "structuredContent")
    text
  end

  @doc "The JSON-RPC response, asserting the HTTP status and JSON."
  def rpc!(conn, status) do
    body = TechatWeb.ApiCase.json!(conn, status)
    assert body["jsonrpc"] == "2.0"
    body
  end

  @doc "Asserts a JSON-RPC error with this status and code; returns its message."
  def rpc_error!(conn, status, code) do
    assert %{"error" => %{"code" => ^code, "message" => message}} = rpc!(conn, status)
    message
  end
end
