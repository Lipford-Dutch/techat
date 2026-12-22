defmodule TechatWeb.Mcp.AgentParityTest do
  use TechatWeb.ApiCase

  import Ecto.Query
  import TechatWeb.McpCase

  alias Techat.{Accounts, Chat, Questions, Repo, Work}
  alias Techat.Accounts.Agents
  alias Techat.Chat.ActionLimiter

  @huge_id 99_999_999_999_999_999_999
  @neg_id -1
  @unknown_id 999_999_999

  defp revoked_agent_token(sam, room) do
    {temp, temp_token} = agent_fixture(sam, %{name: "RevokedMcp", rooms: [room]})
    {:ok, _} = Agents.revoke_agent(Scope.for_member(sam), temp.id)
    temp_token
  end

  defp mcp_401!(token, tool, args) do
    conn = legacy(token, 1, "tools/call", %{"name" => tool, "arguments" => args})
    assert error!(conn, 401) == "unauthorized"
  end

  describe "delete_message" do
    test "deletes own message idempotently and enforces access, scopes and bad ids", %{
      sam: sam,
      owner: owner,
      general: room,
      agent: agent,
      token: token
    } do
      {:ok, own} = Chat.create_message(Scope.for_member(agent), room, %{"body" => "Temp"})
      {:ok, others} = Chat.create_message(Scope.for_member(sam), room, %{"body" => "Sam's"})
      secret = room_fixture(owner, %{"name" => "Secret Del", "kind" => "private"})
      {:ok, secret_msg} = Chat.create_message(Scope.for_member(owner), secret, %{"body" => "Shh"})

      {text1, s1} = call_tool(token, "delete_message", %{"message_id" => own.id}) |> tool_ok!()
      assert text1 =~ "Removed ##{own.id}"
      assert s1 == %{"id" => own.id, "deleted" => true}

      # Idempotent repeat succeeds
      {text2, s2} = call_tool(token, "delete_message", %{"message_id" => own.id}) |> tool_ok!()
      assert text2 =~ "already removed"
      assert s2 == %{"id" => own.id, "deleted" => true}

      # Another member's message & inaccessible room
      assert tool_error!(call_tool(token, "delete_message", %{"message_id" => others.id})) =~
               "not see it"

      assert tool_error!(call_tool(token, "delete_message", %{"message_id" => secret_msg.id})) =~
               "not see it"

      # Personal token without write
      {_, pat_ro} = pat_fixture(sam, ["read"], "RO")

      assert tool_error!(call_tool(pat_ro, "delete_message", %{"message_id" => others.id})) =~
               "write scope"

      # Revoked token -> 401
      revoked = revoked_agent_token(sam, room)
      mcp_401!(revoked, "delete_message", %{"message_id" => own.id})

      # Unknown, huge, negative ids
      for bad <- [@unknown_id, @huge_id, @neg_id] do
        assert tool_error!(call_tool(token, "delete_message", %{"message_id" => bad}))
      end
    end

    test "deleting a waiting question's message withdraws it and check_answer explains why", %{
      sam: sam,
      token: token
    } do
      {_, q} =
        call_tool(token, "ask_question", %{"room" => "general", "body" => "Merge now?"})
        |> tool_ok!()

      assert Questions.count_waiting_on_me(Scope.for_member(sam)) == 1

      {_, _} =
        call_tool(token, "delete_message", %{"message_id" => q["message_id"]}) |> tool_ok!()

      assert Questions.count_waiting_on_me(Scope.for_member(sam)) == 0

      {text, checked} =
        call_tool(token, "check_answer", %{"question_id" => q["id"]}) |> tool_ok!()

      assert checked["status"] == "withdrawn"
      assert checked["withdrawn_reason"] == "message_deleted"
      assert text =~ "withdrawn"
      assert text =~ "Its message was removed."
    end

    test "delete_message enforces the per-member delete action rate limit", %{
      general: room,
      agent: agent,
      token: token
    } do
      prev = Application.get_env(:techat, ActionLimiter)
      Application.put_env(:techat, ActionLimiter, limits: [delete: {1, 60}])
      ActionLimiter.reset()

      on_exit(fn ->
        if prev,
          do: Application.put_env(:techat, ActionLimiter, prev),
          else: Application.delete_env(:techat, ActionLimiter)

        ActionLimiter.reset()
      end)

      scope = Scope.for_member(agent)
      {:ok, m1} = Chat.create_message(scope, room, %{"body" => "First"})
      {:ok, m2} = Chat.create_message(scope, room, %{"body" => "Second"})

      {_, _} = call_tool(token, "delete_message", %{"message_id" => m1.id}) |> tool_ok!()

      assert tool_error!(call_tool(token, "delete_message", %{"message_id" => m2.id})) =~
               "Too fast"
    end
  end

  describe "react" do
    test "adds and removes reactions, exposes reactions on messages, and enforces rules", %{
      sam: sam,
      owner: owner,
      general: room,
      token: token
    } do
      {:ok, msg} = Chat.create_message(Scope.for_member(sam), room, %{"body" => "Ship it"})
      secret = room_fixture(owner, %{"name" => "Secret React MCP", "kind" => "private"})
      {:ok, secret_msg} = Chat.create_message(Scope.for_member(owner), secret, %{"body" => "Shh"})
      {_, pat_ro} = pat_fixture(sam, ["read"], "RO")

      # Default on: true
      {text, s} =
        call_tool(token, "react", %{"message_id" => msg.id, "reaction" => "thumbs_up"})
        |> tool_ok!()

      assert text =~ "Reacted with thumbs_up"

      assert s["reactions"] == [
               %{"key" => "thumbs_up", "label" => "Agree", "count" => 1, "mine" => true}
             ]

      # Visible in read_room
      {room_text, room_s} = call_tool(token, "read_room", %{"room" => "general"}) |> tool_ok!()
      assert room_text =~ "thumbs_up (1)"
      found = Enum.find(room_s["messages"], &(&1["id"] == msg.id))

      assert found["reactions"] == [
               %{"key" => "thumbs_up", "label" => "Agree", "count" => 1, "mine" => true}
             ]

      # Remove with on: false
      {text_off, s_off} =
        call_tool(token, "react", %{
          "message_id" => msg.id,
          "reaction" => "thumbs_up",
          "on" => false
        })
        |> tool_ok!()

      assert text_off =~ "Removed thumbs_up"
      assert s_off["reactions"] == []

      # Unknown reaction
      assert tool_error!(
               call_tool(token, "react", %{"message_id" => msg.id, "reaction" => "fire"})
             ) =~ "Unknown reaction"

      # Room not in
      assert tool_error!(
               call_tool(token, "react", %{"message_id" => secret_msg.id, "reaction" => "check"})
             ) =~ "not see it"

      # Personal token without write
      assert tool_error!(
               call_tool(pat_ro, "react", %{"message_id" => msg.id, "reaction" => "check"})
             ) =~ "write scope"

      # Revoked token
      revoked = revoked_agent_token(sam, room)
      mcp_401!(revoked, "react", %{"message_id" => msg.id, "reaction" => "check"})

      # Unknown, huge, negative ids
      for bad <- [@unknown_id, @huge_id, @neg_id] do
        assert tool_error!(
                 call_tool(token, "react", %{"message_id" => bad, "reaction" => "check"})
               )
      end
    end
  end

  describe "list_pins and pin_message" do
    test "pins, lists newest pin first, unpins, and enforces access, scopes and bad ids", %{
      sam: sam,
      owner: owner,
      general: room,
      token: token
    } do
      {:ok, m1} = Chat.create_message(Scope.for_member(sam), room, %{"body" => "Pin one"})

      {:ok, m2} =
        Chat.create_message(Scope.for_member(sam), room, %{"body" => "**Pin** two\nmore"})

      secret = room_fixture(owner, %{"name" => "Secret Pin MCP", "kind" => "private"})
      {:ok, secret_msg} = Chat.create_message(Scope.for_member(owner), secret, %{"body" => "Shh"})

      {_, pat_ro} = pat_fixture(sam, ["read"], "RO")
      {_, pat_wo} = pat_fixture(sam, ["write"], "WO")

      {t1, _} = call_tool(token, "pin_message", %{"message_id" => m1.id}) |> tool_ok!()
      assert t1 =~ "Pinned ##{m1.id}"
      Process.sleep(5)

      {t2, _} =
        call_tool(token, "pin_message", %{"message_id" => m2.id, "on" => true}) |> tool_ok!()

      assert t2 =~ "Pinned ##{m2.id}"

      {list_text, list_s} = call_tool(token, "list_pins", %{"room" => "general"}) |> tool_ok!()
      assert list_text =~ "**Pin** two"
      assert Enum.map(list_s["pins"], & &1["id"]) == [m2.id, m1.id]
      assert hd(list_s["pins"])["preview"] == "Pin two"

      {t3, _} =
        call_tool(token, "pin_message", %{"message_id" => m2.id, "on" => false}) |> tool_ok!()

      assert t3 =~ "Unpinned ##{m2.id}"

      {_, list_s2} = call_tool(token, "list_pins", %{"room" => "general"}) |> tool_ok!()
      assert Enum.map(list_s2["pins"], & &1["id"]) == [m1.id]

      # Room not in
      assert tool_error!(call_tool(token, "list_pins", %{"room" => secret.slug})) =~ "not see it"

      assert tool_error!(call_tool(token, "pin_message", %{"message_id" => secret_msg.id})) =~
               "not see it"

      # Scopes
      assert tool_error!(call_tool(pat_ro, "pin_message", %{"message_id" => m2.id})) =~
               "write scope"

      assert tool_error!(call_tool(pat_wo, "list_pins", %{"room" => "general"})) =~ "read scope"

      # Revoked token
      revoked = revoked_agent_token(sam, room)
      mcp_401!(revoked, "list_pins", %{"room" => "general"})
      mcp_401!(revoked, "pin_message", %{"message_id" => m2.id})

      # Bad ids
      for bad <- [@unknown_id, @huge_id, @neg_id] do
        assert tool_error!(call_tool(token, "pin_message", %{"message_id" => bad}))
      end
    end
  end

  describe "list_members" do
    test "lists room members without emails and enforces access and scopes", %{
      sam: sam,
      owner: owner,
      general: room,
      agent: agent,
      token: token
    } do
      guest = member_fixture(%{name: "Gus Guest"})
      Repo.update_all(from(m in Accounts.Member, where: m.id == ^guest.id), set: [role: "guest"])
      secret = room_fixture(owner, %{"name" => "Secret Mem MCP", "kind" => "private"})
      {_, pat_wo} = pat_fixture(sam, ["write"], "WO")

      {text, s} = call_tool(token, "list_members", %{"room" => "general"}) |> tool_ok!()
      assert text =~ "Claude (id #{agent.id}, agent of Sam)"
      assert text =~ "Gus Guest (id #{guest.id}, person, guest)"
      refute text =~ sam.email
      refute text =~ owner.email
      refute text =~ guest.email

      claude = Enum.find(s["members"], &(&1["id"] == agent.id))

      assert claude == %{
               "id" => agent.id,
               "name" => "Claude",
               "kind" => "agent",
               "owner" => %{"id" => sam.id, "name" => "Sam"}
             }

      assert tool_error!(call_tool(token, "list_members", %{"room" => secret.slug})) =~
               "not see it"

      assert tool_error!(call_tool(pat_wo, "list_members", %{"room" => "general"})) =~
               "read scope"

      revoked = revoked_agent_token(sam, room)
      mcp_401!(revoked, "list_members", %{"room" => "general"})

      # Agent whose owner is deactivated is excluded
      dana = member_fixture(%{name: "DanaMcp"})
      {dana_bot, _} = agent_fixture(dana, %{name: "DanaBotMcp", rooms: [room]})
      {:ok, _} = Accounts.Admin.deactivate_member(Scope.for_member(owner), dana.id)

      {text_after, s_after} =
        call_tool(token, "list_members", %{"room" => "general"}) |> tool_ok!()

      refute text_after =~ "DanaBotMcp"
      refute dana_bot.id in Enum.map(s_after["members"], & &1["id"])
    end
  end

  describe "get_work and cancel_work" do
    test "follows and cancels work requests and enforces authorization, scopes and bad ids", %{
      sam: sam,
      owner: owner,
      general: room,
      agent: agent,
      token: token
    } do
      {:ok, msg} = Chat.create_message(Scope.for_member(sam), room, %{"body" => "Build it"})
      {:ok, req} = Work.ask_to_start(Scope.for_member(sam), msg.id, agent.id)

      {_, sam_rw} = pat_fixture(sam, ["read", "write"], "Sam RW")
      {_, sam_ro} = pat_fixture(sam, ["read"], "Sam RO")
      {_, sam_wo} = pat_fixture(sam, ["write"], "Sam WO")
      {_, owner_rw} = pat_fixture(owner, ["read", "write"], "Owner RW")

      # Agent and owner can follow it
      for tok <- [token, sam_rw] do
        {text, s} = call_tool(tok, "get_work", %{"work_id" => req.id}) |> tool_ok!()
        assert text =~ "Work request ##{req.id}"
        assert s["id"] == req.id
        assert s["status"] == "queued"
      end

      # Unrelated person cannot see or cancel
      assert tool_error!(call_tool(owner_rw, "get_work", %{"work_id" => req.id})) =~ "not see it"

      assert tool_error!(call_tool(owner_rw, "cancel_work", %{"work_id" => req.id})) =~
               "not see it"

      # Agent cannot cancel
      assert tool_error!(call_tool(token, "cancel_work", %{"work_id" => req.id})) =~ "not see it"

      # Scopes: read-only refused; write without start_agents may cancel
      assert tool_error!(call_tool(sam_wo, "get_work", %{"work_id" => req.id})) =~ "read scope"

      assert tool_error!(call_tool(sam_ro, "cancel_work", %{"work_id" => req.id})) =~
               "write scope"

      # Owner cancels it with a write-only token (no start_agents scope)
      {text, s} = call_tool(sam_wo, "cancel_work", %{"work_id" => req.id}) |> tool_ok!()
      assert text =~ "Cancelled work request ##{req.id}"
      assert s["status"] == "cancelled"

      # Cancelling again is refused
      assert tool_error!(call_tool(sam_rw, "cancel_work", %{"work_id" => req.id})) =~
               "already ended"

      # Revoked token
      revoked = revoked_agent_token(sam, room)
      mcp_401!(revoked, "get_work", %{"work_id" => req.id})
      mcp_401!(revoked, "cancel_work", %{"work_id" => req.id})

      # Bad ids
      for bad <- [@unknown_id, @huge_id, @neg_id] do
        assert tool_error!(call_tool(sam_rw, "get_work", %{"work_id" => bad}))
        assert tool_error!(call_tool(sam_rw, "cancel_work", %{"work_id" => bad}))
      end
    end
  end

  describe "idempotency_key on post_message and ask_question" do
    test "replays identical post_message and refuses reused key with different arguments", %{
      token: token,
      general: room,
      sam: sam
    } do
      args = %{"room" => "general", "body" => "Once only", "idempotency_key" => "mcp-post-1"}
      {_, s1} = call_tool(token, "post_message", args) |> tool_ok!()
      {_, s2} = call_tool(token, "post_message", args) |> tool_ok!()
      assert s1["id"] == s2["id"]

      {:ok, msgs, _} = Chat.list_messages(Scope.for_member(sam), room)
      assert Enum.count(msgs, &(&1.body == "Once only")) == 1

      # Same key with different arguments -> refused
      assert tool_error!(
               call_tool(token, "post_message", %{
                 "room" => "general",
                 "body" => "Different body",
                 "idempotency_key" => "mcp-post-1"
               })
             ) =~ "already used"

      # Same key on ask_question -> refused
      assert tool_error!(
               call_tool(token, "ask_question", %{
                 "room" => "general",
                 "body" => "Once only",
                 "idempotency_key" => "mcp-post-1"
               })
             ) =~ "already used"

      # Invalid key -> refused
      assert tool_error!(
               call_tool(token, "post_message", %{
                 "room" => "general",
                 "body" => "Bad key",
                 "idempotency_key" => "has space"
               })
             ) =~ "printable ASCII"
    end

    test "replays identical ask_question and refuses reused key with different arguments", %{
      token: token
    } do
      args = %{
        "room" => "general",
        "body" => "Deploy now?",
        "choices" => ["Yes", "No"],
        "idempotency_key" => "mcp-ask-1"
      }

      {_, q1} = call_tool(token, "ask_question", args) |> tool_ok!()
      {_, q2} = call_tool(token, "ask_question", args) |> tool_ok!()
      assert q1["id"] == q2["id"]
      assert q1["message_id"] == q2["message_id"]

      # Different body with same key -> refused
      assert tool_error!(
               call_tool(token, "ask_question", %{
                 "room" => "general",
                 "body" => "Deploy later?",
                 "idempotency_key" => "mcp-ask-1"
               })
             ) =~ "already used"
    end
  end

  describe "edit_message with personal token" do
    test "allows editing own message with write scope and refuses read-only and bad ids", %{
      sam: sam,
      owner: owner,
      general: room
    } do
      {:ok, own} = Chat.create_message(Scope.for_member(sam), room, %{"body" => "V1"})
      {:ok, others} = Chat.create_message(Scope.for_member(owner), room, %{"body" => "Other"})
      {_, pat_rw} = pat_fixture(sam, ["read", "write"], "RW")
      {_, pat_ro} = pat_fixture(sam, ["read"], "RO")

      {_, s} =
        call_tool(pat_rw, "edit_message", %{"message_id" => own.id, "body" => "V2"}) |> tool_ok!()

      assert s["body"] == "V2"

      assert tool_error!(
               call_tool(pat_rw, "edit_message", %{"message_id" => others.id, "body" => "No"})
             ) =~
               "not see it"

      assert tool_error!(
               call_tool(pat_ro, "edit_message", %{"message_id" => own.id, "body" => "No"})
             ) =~
               "write scope"

      for bad <- [@unknown_id, @huge_id, @neg_id] do
        assert tool_error!(
                 call_tool(pat_rw, "edit_message", %{"message_id" => bad, "body" => "No"})
               )
      end
    end
  end
end
