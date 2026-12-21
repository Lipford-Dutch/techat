defmodule TechatWeb.Api.AuthTest do
  use TechatWeb.ApiCase

  import ExUnit.CaptureLog

  alias Techat.Accounts.Agents

  test "a valid token reads the agent's rooms", %{token: token} do
    assert %{"rooms" => [%{"slug" => "general", "kind" => "open"}]} =
             json!(get_api(token, "/api/rooms"), 200)
  end

  test "a missing token is 401", %{} do
    conn = get_api(nil, "/api/rooms")
    assert error!(conn, 401) == "unauthorized"
    assert get_resp_header(conn, "www-authenticate") == [~s(Bearer realm="techat")]
  end

  test "a wrong, malformed or misplaced token is 401", %{token: token} do
    for header <- [
          "Bearer tca_" <> String.duplicate("A", 43),
          "Bearer " <> token <> "x",
          "Basic " <> token,
          "Bearer",
          "Bearer ",
          "Bearer " <> token <> " x",
          token,
          "Bearer " <> String.duplicate("x", 5_000)
        ] do
      conn =
        build_conn()
        |> put_req_header("authorization", header)
        |> get("/api/rooms")

      assert error!(conn, 401) == "unauthorized"
    end

    # Never from the query string or a cookie.
    assert error!(get_api(nil, "/api/rooms?token=" <> token), 401) == "unauthorized"
    assert error!(get_api(nil, "/api/rooms?access_token=" <> token), 401) == "unauthorized"
  end

  test "the scheme is case-insensitive, and may be followed by more than one space",
       %{token: token} do
    for header <- [
          "bearer " <> token,
          "BEARER " <> token,
          "Bearer  " <> token,
          "Bearer   " <> token
        ] do
      conn = build_conn() |> put_req_header("authorization", header) |> get("/api/rooms")
      assert json!(conn, 200), header
    end

    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer  " <> token)
      |> put_req_header("content-type", "application/json")
      |> post("/mcp", Jason.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/list"}))

    assert %{"result" => %{"tools" => [_ | _]}} = json_response(conn, 200)
  end

  test "a revoked token is 401", %{sam: sam, agent: agent, token: token} do
    {:ok, _} = Agents.revoke_agent(Scope.for_member(sam), agent.id)
    assert error!(get_api(token, "/api/rooms"), 401) == "unauthorized"
  end

  test "a replaced token is 401", %{sam: sam, agent: agent, token: token} do
    {:ok, _new} = Agents.new_token(Scope.for_member(sam), agent.id)
    assert error!(get_api(token, "/api/rooms"), 401) == "unauthorized"
  end

  test "a person's session cookie is not an API credential", %{sam: sam} do
    conn = build_conn() |> sign_in_member(sam) |> get("/api/rooms")
    assert error!(conn, 401) == "unauthorized"
  end

  test "the token never reaches the log", %{token: token, general: general} do
    Logger.put_module_level(Phoenix.Logger, :debug)
    previous = Logger.level()
    Logger.configure(level: :debug)

    on_exit(fn ->
      Logger.configure(level: previous)
      Logger.delete_module_level(Phoenix.Logger)
    end)

    log =
      capture_log([level: :debug], fn ->
        get_api(token, "/api/rooms")
        post_json(token, "/api/rooms/#{general.slug}/messages", %{"body" => "Logged?"})
        # A token sent where it does not belong is filtered too.
        get_api(nil, "/api/rooms?token=" <> token)
        post_json(nil, "/api/rooms/general/messages", %{"body" => "x", "token" => token})
        post_json(nil, "/api/rooms/general/messages", %{"body" => "x", "authorization" => token})
      end)

    assert log =~ "/api/rooms"
    "tca_" <> secret = token
    refute log =~ secret
    assert log =~ "[FILTERED]"
  end

  test "nothing under /api is HTML, even when HTML is asked for", %{token: token} do
    conn =
      build_conn()
      |> put_req_header("accept", "text/html")
      |> put_req_header("authorization", "Bearer " <> token)
      |> get("/api/rooms")

    assert json!(conn, 200)

    conn = build_conn() |> put_req_header("accept", "text/html") |> get("/api/rooms")
    assert error!(conn, 401) == "unauthorized"

    for path <- ["/api", "/api/", "/api/nope", "/api/rooms/general", "/api/questions"] do
      assert error!(get_api(token, path), 404) == "not_found"
    end

    conn = token |> api_conn() |> dispatch(TechatWeb.Endpoint, :delete, "/api/rooms")
    assert error!(conn, 404) == "not_found"
  end

  test "an unknown path is 404 without a token too", %{} do
    assert error!(get_api(nil, "/api/nope"), 404) == "not_found"
  end
end
