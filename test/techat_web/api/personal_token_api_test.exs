defmodule TechatWeb.Api.PersonalTokenApiTest do
  use TechatWeb.ApiCase

  import TechatWeb.McpCase

  alias Techat.Accounts.PersonalTokens

  describe "/api with a personal access token" do
    test "reads and posts as the person", %{sam: sam} do
      {_, token} = pat_fixture(sam)

      assert %{"rooms" => rooms} = json!(get_api(token, "/api/rooms"), 200)
      assert "general" in Enum.map(rooms, & &1["slug"])

      assert %{"author" => %{"id" => id, "kind" => "person"}} =
               json!(
                 post_json(token, "/api/rooms/general/messages", %{body: "From a script"}),
                 201
               )

      assert id == sam.id
    end

    test "a read-only token reads but may not post", %{sam: sam} do
      {_, token} = pat_fixture(sam, ["read"])

      assert json!(get_api(token, "/api/rooms/general/messages"), 200)

      conn = post_json(token, "/api/rooms/general/messages", %{body: "Nope"})
      assert error!(conn, 403) == "insufficient_scope"

      assert get_resp_header(conn, "www-authenticate") == [
               ~s(Bearer realm="techat", error="insufficient_scope", scope="write")
             ]
    end

    test "a write-only token may not read", %{sam: sam} do
      {_, token} = pat_fixture(sam, ["write"])
      assert error!(get_api(token, "/api/rooms"), 403) == "insufficient_scope"
      assert json!(post_json(token, "/api/rooms/general/messages", %{body: "Blind"}), 201)
    end

    test "sees only what the person may see", %{owner: owner, sam: sam} do
      private = room_fixture(owner, %{"name" => "secret", "kind" => "private"})
      {_, token} = pat_fixture(sam)

      assert error!(get_api(token, "/api/rooms/#{private.slug}/messages"), 404) == "not_found"
    end

    test "a revoked token or a deactivated person is 401", %{owner: owner, sam: sam} do
      {record, token} = pat_fixture(sam)
      assert json!(get_api(token, "/api/rooms"), 200)

      :ok = PersonalTokens.revoke_token(Scope.for_member(sam), record.id)
      assert error!(get_api(token, "/api/rooms"), 401) == "unauthorized"

      {_, token2} = pat_fixture(sam, ["read"], "Second")
      {:ok, _} = Techat.Accounts.Admin.deactivate_member(Scope.for_member(owner), sam.id)
      assert error!(get_api(token2, "/api/rooms"), 401) == "unauthorized"
    end

    test "a malformed query with a valid token is 400, not 401", %{sam: sam} do
      {_, token} = pat_fixture(sam)
      assert error!(get_api(token, "/api/rooms?x=%FF%FE"), 400) == "bad_request"
    end
  end

  describe "POST /api/messages/:id/work" do
    setup %{sam: sam, general: general} do
      %{message: message_fixture(sam, general, "Fix the flaky test")}
    end

    test "needs the start_agents scope", %{sam: sam, agent: agent, message: message} do
      {_, token} = pat_fixture(sam)
      conn = post_json(token, "/api/messages/#{message.id}/work", %{agent_id: agent.id})
      assert error!(conn, 403) == "insufficient_scope"

      assert get_resp_header(conn, "www-authenticate") == [
               ~s(Bearer realm="techat", error="insufficient_scope", scope="start_agents")
             ]
    end

    test "with start_agents and write, asks the agent to start", %{
      sam: sam,
      agent: agent,
      message: message
    } do
      {_, token} = pat_fixture(sam, ["write", "start_agents"])

      assert %{
               "status" => "queued",
               "agent" => %{"id" => agent_id, "name" => "Claude"},
               "message_id" => message_id,
               "title" => "Fix the flaky test"
             } =
               json!(
                 post_json(token, "/api/messages/#{message.id}/work", %{agent_id: agent.id}),
                 201
               )

      assert agent_id == agent.id
      assert message_id == message.id

      assert error!(
               post_json(token, "/api/messages/#{message.id}/work", %{agent_id: agent.id}),
               422
             ) == "already_asked"

      already = post_json(token, "/api/messages/#{message.id}/work", %{agent_id: agent.id})
      assert json!(already, 422)["error"]["message"] =~ "already has an open request"
    end

    test "work refusals carry specific sentences", %{sam: sam, general: general, message: message} do
      {_, token} = pat_fixture(sam, ["write", "start_agents"])
      {other_agent, _} = agent_fixture(sam, %{name: "Other", rooms: []})

      conn = post_json(token, "/api/messages/#{message.id}/work", %{agent_id: other_agent.id})
      body = json!(conn, 422)
      assert body["error"]["code"] == "agent_not_in_room"
      assert body["error"]["message"] == "That agent is not in this room."

      assert TechatWeb.Api.Errors.refusal(:not_joined) == "Join the room first."
      assert TechatWeb.Api.Errors.refusal(:one_agent) =~ "one agent"

      # A person's token asking a question gets 403 agents_only.
      q_conn =
        post_json(token, "/api/rooms/#{general.slug}/questions", %{body: "Can a person ask?"})

      q_body = json!(q_conn, 403)
      assert q_body["error"]["code"] == "agents_only"
      assert q_body["error"]["message"] =~ "agent"
    end

    test "start_agents alone is not enough to post", %{sam: sam, agent: agent, message: message} do
      {_, token} = pat_fixture(sam, ["start_agents"])
      conn = post_json(token, "/api/messages/#{message.id}/work", %{agent_id: agent.id})
      assert error!(conn, 403) == "insufficient_scope"
    end

    test "only the agent's owner, or someone they allowed, may ask", %{
      owner: owner,
      agent: agent,
      message: message
    } do
      {_, token} = pat_fixture(owner, ["write", "start_agents"])
      conn = post_json(token, "/api/messages/#{message.id}/work", %{agent_id: agent.id})
      assert error!(conn, 403) == "not_allowed"
    end

    test "an agent's token may not ask", %{token: agent_token, agent: agent, message: message} do
      conn = post_json(agent_token, "/api/messages/#{message.id}/work", %{agent_id: agent.id})
      assert error!(conn, 403) == "people_only"
    end

    test "agent_id is required", %{sam: sam, message: message} do
      {_, token} = pat_fixture(sam, ["write", "start_agents"])

      assert error!(post_json(token, "/api/messages/#{message.id}/work", %{}), 400) ==
               "bad_request"

      assert error!(post_json(token, "/api/messages/#{message.id}/work", %{agent_id: "x"}), 400) ==
               "bad_request"
    end
  end

  describe "/mcp with a personal access token" do
    test "a read token lists rooms but may not post", %{sam: sam} do
      {_, token} = pat_fixture(sam, ["read"])

      {text, _} = tool_ok!(call_tool(token, "list_rooms", %{}))
      assert text =~ "general"

      text =
        tool_error!(call_tool(token, "post_message", %{"room" => "general", "body" => "Hi"}))

      assert text =~ "does not have the write scope"
    end

    test "a write token posts as the person", %{sam: sam} do
      {_, token} = pat_fixture(sam, ["write"])

      {_, %{"author" => %{"id" => id}}} =
        tool_ok!(call_tool(token, "post_message", %{"room" => "general", "body" => "Hi"}))

      assert id == sam.id

      assert tool_error!(call_tool(token, "list_rooms", %{})) =~ "does not have the read scope"
    end
  end
end
