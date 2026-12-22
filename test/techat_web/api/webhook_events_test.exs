defmodule TechatWeb.Api.WebhookEventsTest do
  use TechatWeb.ApiCase

  import TechatWeb.McpCase, only: [call_tool: 3, tool_ok!: 1]

  alias Techat.{Chat, FakePush, Webhooks}
  alias Techat.Webhooks.Signature

  defp delete_api(token, path),
    do: Phoenix.ConnTest.dispatch(api_conn(token), TechatWeb.Endpoint, :delete, path)

  defp put_api(token, path),
    do: Phoenix.ConnTest.dispatch(api_conn(token), TechatWeb.Endpoint, :put, path)

  defp patch_json(token, path, body) do
    token
    |> api_conn([{"content-type", "application/json"}])
    |> Phoenix.ConnTest.dispatch(TechatWeb.Endpoint, :patch, path, Jason.encode!(body))
  end

  setup %{owner: owner} do
    service = FakePush.start()

    {:ok, _webhook, secret} =
      Webhooks.add_webhook(Scope.for_member(owner), %{
        "name" => "parity-hook",
        "url" => service.url <> "/in",
        "allow_private" => true,
        "events" => ["message.updated", "message.deleted"]
      })

    %{service: service, secret: secret}
  end

  describe "REST API edit, delete, react and pin" do
    test "PATCH /api/messages/:id and DELETE /api/messages/:id fire message.updated and message.deleted for agent and personal tokens",
         %{sam: sam, general: room, agent: agent, token: agent_token, secret: secret} do
      {_, pat_rw} = pat_fixture(sam, ["read", "write"], "RW")

      {:ok, agent_msg} =
        Chat.create_message(Scope.for_member(agent), room, %{"body" => "Agent v1"})

      {:ok, sam_msg} = Chat.create_message(Scope.for_member(sam), room, %{"body" => "Sam v1"})

      # Agent edit via REST -> message.updated
      assert json!(
               patch_json(agent_token, "/api/messages/#{agent_msg.id}", %{body: "Agent v2"}),
               200
             )

      assert_receive {:push_request, req1}
      assert :ok = verify(secret, req1)
      body1 = Jason.decode!(req1.body)
      assert body1["type"] == "message.updated"
      assert body1["data"]["message"]["id"] == agent_msg.id
      assert body1["data"]["message"]["body"] == "Agent v2"
      assert is_binary(body1["data"]["message"]["edited_at"])

      # Personal token edit via REST -> message.updated
      assert json!(patch_json(pat_rw, "/api/messages/#{sam_msg.id}", %{body: "Sam v2"}), 200)
      assert_receive {:push_request, req2}
      assert :ok = verify(secret, req2)
      body2 = Jason.decode!(req2.body)
      assert body2["type"] == "message.updated"
      assert body2["data"]["message"]["id"] == sam_msg.id
      assert body2["data"]["message"]["body"] == "Sam v2"

      # No-op edit sends nothing
      assert json!(patch_json(pat_rw, "/api/messages/#{sam_msg.id}", %{body: "Sam v2"}), 200)
      refute_receive {:push_request, _}, 50

      # Agent delete via REST -> message.deleted (no body), repeat is idempotent and sends nothing
      assert delete_api(agent_token, "/api/messages/#{agent_msg.id}").status == 204
      assert_receive {:push_request, req3}
      assert :ok = verify(secret, req3)
      refute req3.body =~ "Agent v2"
      body3 = Jason.decode!(req3.body)
      assert body3["type"] == "message.deleted"
      assert body3["data"]["message"]["id"] == agent_msg.id
      assert is_binary(body3["data"]["message"]["deleted_at"])

      assert delete_api(agent_token, "/api/messages/#{agent_msg.id}").status == 204
      refute_receive {:push_request, _}, 50

      # Personal token delete via REST -> message.deleted
      assert delete_api(pat_rw, "/api/messages/#{sam_msg.id}").status == 204
      assert_receive {:push_request, req4}
      assert :ok = verify(secret, req4)
      refute req4.body =~ "Sam v2"
      assert Jason.decode!(req4.body)["type"] == "message.deleted"
    end

    test "reactions and pins over REST send neither message.updated nor message.deleted",
         %{general: room, agent: agent, token: agent_token} do
      {:ok, msg} = Chat.create_message(Scope.for_member(agent), room, %{"body" => "Pin me"})

      assert json!(put_api(agent_token, "/api/messages/#{msg.id}/reactions/check"), 200)
      assert json!(delete_api(agent_token, "/api/messages/#{msg.id}/reactions/check"), 200)
      assert json!(put_api(agent_token, "/api/messages/#{msg.id}/pin"), 200)
      assert json!(delete_api(agent_token, "/api/messages/#{msg.id}/pin"), 200)

      refute_receive {:push_request, _}, 50
    end
  end

  describe "MCP edit_message, delete_message, react and pin_message" do
    test "MCP edit_message and delete_message fire message.updated and message.deleted; react and pin_message send neither",
         %{sam: sam, general: room, agent: agent, token: agent_token, secret: secret} do
      {_, pat_rw} = pat_fixture(sam, ["read", "write"], "RW")
      {:ok, agent_msg} = Chat.create_message(Scope.for_member(agent), room, %{"body" => "MCP a1"})
      {:ok, sam_msg} = Chat.create_message(Scope.for_member(sam), room, %{"body" => "MCP s1"})

      # React and pin over MCP send neither event
      tool_ok!(
        call_tool(agent_token, "react", %{
          "message_id" => agent_msg.id,
          "reaction" => "check",
          "on" => true
        })
      )

      tool_ok!(
        call_tool(agent_token, "react", %{
          "message_id" => agent_msg.id,
          "reaction" => "check",
          "on" => false
        })
      )

      tool_ok!(
        call_tool(agent_token, "pin_message", %{"message_id" => agent_msg.id, "on" => true})
      )

      tool_ok!(
        call_tool(agent_token, "pin_message", %{"message_id" => agent_msg.id, "on" => false})
      )

      refute_receive {:push_request, _}, 50

      # MCP edit_message (agent token & personal token) -> message.updated
      tool_ok!(
        call_tool(agent_token, "edit_message", %{
          "message_id" => agent_msg.id,
          "body" => "MCP a2"
        })
      )

      assert_receive {:push_request, req1}
      assert :ok = verify(secret, req1)
      assert Jason.decode!(req1.body)["type"] == "message.updated"
      assert Jason.decode!(req1.body)["data"]["message"]["body"] == "MCP a2"

      tool_ok!(
        call_tool(pat_rw, "edit_message", %{"message_id" => sam_msg.id, "body" => "MCP s2"})
      )

      assert_receive {:push_request, req2}
      assert :ok = verify(secret, req2)
      assert Jason.decode!(req2.body)["type"] == "message.updated"
      assert Jason.decode!(req2.body)["data"]["message"]["body"] == "MCP s2"

      # MCP delete_message (agent token & personal token) -> message.deleted, repeat sends nothing
      tool_ok!(call_tool(agent_token, "delete_message", %{"message_id" => agent_msg.id}))
      assert_receive {:push_request, req3}
      assert :ok = verify(secret, req3)
      refute req3.body =~ "MCP a2"
      assert Jason.decode!(req3.body)["type"] == "message.deleted"

      tool_ok!(call_tool(agent_token, "delete_message", %{"message_id" => agent_msg.id}))
      refute_receive {:push_request, _}, 50

      tool_ok!(call_tool(pat_rw, "delete_message", %{"message_id" => sam_msg.id}))
      assert_receive {:push_request, req4}
      assert :ok = verify(secret, req4)
      refute req4.body =~ "MCP s2"
      assert Jason.decode!(req4.body)["type"] == "message.deleted"
    end
  end

  defp verify(secret, req) do
    h = req.headers

    Signature.verify(
      secret,
      h["webhook-id"],
      h["webhook-timestamp"],
      h["webhook-signature"],
      req.body
    )
  end
end
