defmodule TechatWeb.Api.AgentParityTest do
  use TechatWeb.ApiCase

  import Ecto.Query
  alias Techat.{Accounts, Chat, Repo, Work}
  alias Techat.Accounts.Agents

  @huge_id "99999999999999999999"
  @neg_id "-1"
  @unknown_id "999999999"

  defp delete_api(token, path),
    do: Phoenix.ConnTest.dispatch(api_conn(token), TechatWeb.Endpoint, :delete, path)

  defp put_api(token, path),
    do: Phoenix.ConnTest.dispatch(api_conn(token), TechatWeb.Endpoint, :put, path)

  defp patch_json(token, path, body) do
    token
    |> api_conn([{"content-type", "application/json"}])
    |> Phoenix.ConnTest.dispatch(TechatWeb.Endpoint, :patch, path, Jason.encode!(body))
  end

  defp revoked_agent_token(sam, room) do
    {temp, temp_token} = agent_fixture(sam, %{name: "Revoked", rooms: [room]})
    {:ok, _} = Agents.revoke_agent(Scope.for_member(sam), temp.id)
    temp_token
  end

  describe "DELETE /api/messages/:id" do
    test "deletes own message idempotently and enforces access, scopes and bad ids", %{
      sam: sam,
      owner: owner,
      general: room,
      agent: agent,
      token: token
    } do
      {:ok, own} = Chat.create_message(Scope.for_member(agent), room, %{"body" => "Temporary"})
      {:ok, others} = Chat.create_message(Scope.for_member(sam), room, %{"body" => "Sam's"})
      secret = room_fixture(owner, %{"name" => "Secret", "kind" => "private"})
      {:ok, secret_msg} = Chat.create_message(Scope.for_member(owner), secret, %{"body" => "Shh"})

      # Allowed: agent deletes its own message -> 204
      conn = delete_api(token, "/api/messages/#{own.id}")
      assert conn.status == 204
      assert conn.resp_body == ""

      # Idempotent repeat -> 204
      conn2 = delete_api(token, "/api/messages/#{own.id}")
      assert conn2.status == 204

      # Personal token with write deletes its own message
      {_, pat_rw} = pat_fixture(sam, ["read", "write"], "RW")
      {_, pat_ro} = pat_fixture(sam, ["read"], "RO")
      assert delete_api(pat_rw, "/api/messages/#{others.id}").status == 204
      assert delete_api(pat_rw, "/api/messages/#{others.id}").status == 204

      # Another member's message -> 404
      {:ok, sam_msg} = Chat.create_message(Scope.for_member(sam), room, %{"body" => "Still here"})
      assert error!(delete_api(token, "/api/messages/#{sam_msg.id}"), 404) == "not_found"

      # Room caller is not in -> 404
      assert error!(delete_api(token, "/api/messages/#{secret_msg.id}"), 404) == "not_found"

      # Personal token without write -> 403
      assert error!(delete_api(pat_ro, "/api/messages/#{sam_msg.id}"), 403) ==
               "insufficient_scope"

      # Revoked token -> 401
      revoked = revoked_agent_token(sam, room)
      assert error!(delete_api(revoked, "/api/messages/#{sam_msg.id}"), 401) == "unauthorized"

      # Unknown, huge, negative ids -> 404
      for bad <- [@unknown_id, @huge_id, @neg_id] do
        assert error!(delete_api(token, "/api/messages/#{bad}"), 404) == "not_found"
      end
    end
  end

  describe "PUT and DELETE /api/messages/:id/reactions/:key and reactions on messages" do
    test "adds and removes reactions idempotently, exposes reactions with mine, and enforces rules",
         %{
           sam: sam,
           owner: owner,
           general: room,
           agent: agent,
           token: token
         } do
      {:ok, msg} =
        Chat.create_message(Scope.for_member(sam), room, %{"body" => "Check @Claude please"})

      secret = room_fixture(owner, %{"name" => "Secret React", "kind" => "private"})
      {:ok, secret_msg} = Chat.create_message(Scope.for_member(owner), secret, %{"body" => "Shh"})
      {_, pat_rw} = pat_fixture(sam, ["read", "write"], "RW")
      {_, pat_ro} = pat_fixture(sam, ["read"], "RO")

      # Agent reacts (idempotent on repeat)
      body1 = put_api(token, "/api/messages/#{msg.id}/reactions/check") |> json!(200)

      assert body1["reactions"] == [
               %{"key" => "check", "label" => "Done", "count" => 1, "mine" => true}
             ]

      body2 = put_api(token, "/api/messages/#{msg.id}/reactions/check") |> json!(200)

      assert body2["reactions"] == [
               %{"key" => "check", "label" => "Done", "count" => 1, "mine" => true}
             ]

      # Sam sees mine: false until Sam also reacts
      listed_for_sam = get_api(pat_rw, "/api/rooms/general/messages") |> json!(200)
      sam_view = Enum.find(listed_for_sam["messages"], &(&1["id"] == msg.id))

      assert sam_view["reactions"] == [
               %{"key" => "check", "label" => "Done", "count" => 1, "mine" => false}
             ]

      # Sam reacts too -> count 2, mine: true for both
      sam_reacted = put_api(pat_rw, "/api/messages/#{msg.id}/reactions/check") |> json!(200)

      assert sam_reacted["reactions"] == [
               %{"key" => "check", "label" => "Done", "count" => 2, "mine" => true}
             ]

      # Reactions appear in thread, search, mentions and pins
      thread_json = get_api(token, "/api/messages/#{msg.id}/thread") |> json!(200)

      assert thread_json["parent"]["reactions"] == [
               %{"key" => "check", "label" => "Done", "count" => 2, "mine" => true}
             ]

      search_json = get_api(token, "/api/search?q=please") |> json!(200)

      assert hd(search_json["results"])["reactions"] == [
               %{"key" => "check", "label" => "Done", "count" => 2, "mine" => true}
             ]

      mentions_json = get_api(token, "/api/mentions?after=0") |> json!(200)

      assert hd(mentions_json["mentions"])["reactions"] == [
               %{"key" => "check", "label" => "Done", "count" => 2, "mine" => true}
             ]

      # Agent removes reaction (idempotent on repeat)
      removed1 = delete_api(token, "/api/messages/#{msg.id}/reactions/check") |> json!(200)

      assert removed1["reactions"] == [
               %{"key" => "check", "label" => "Done", "count" => 1, "mine" => false}
             ]

      removed2 = delete_api(token, "/api/messages/#{msg.id}/reactions/check") |> json!(200)

      assert removed2["reactions"] == [
               %{"key" => "check", "label" => "Done", "count" => 1, "mine" => false}
             ]

      # Unknown reaction key -> 422
      assert error!(put_api(token, "/api/messages/#{msg.id}/reactions/rocket"), 422) ==
               "unknown_reaction"

      # Room caller is not in -> 404
      assert error!(put_api(token, "/api/messages/#{secret_msg.id}/reactions/check"), 404) ==
               "not_found"

      # Personal token without write -> 403
      assert error!(put_api(pat_ro, "/api/messages/#{msg.id}/reactions/eyes"), 403) ==
               "insufficient_scope"

      assert error!(delete_api(pat_ro, "/api/messages/#{msg.id}/reactions/check"), 403) ==
               "insufficient_scope"

      # Revoked token -> 401
      revoked = revoked_agent_token(sam, room)

      assert error!(put_api(revoked, "/api/messages/#{msg.id}/reactions/check"), 401) ==
               "unauthorized"

      # Unknown, huge, negative ids -> 404
      for bad <- [@unknown_id, @huge_id, @neg_id] do
        assert error!(put_api(token, "/api/messages/#{bad}/reactions/check"), 404) == "not_found"

        assert error!(delete_api(token, "/api/messages/#{bad}/reactions/check"), 404) ==
                 "not_found"
      end

      # Deleted message -> 404
      {:ok, own} = Chat.create_message(Scope.for_member(agent), room, %{"body" => "Gone"})
      {:ok, _} = Chat.delete_message(Scope.for_member(agent), own.id)
      assert error!(put_api(token, "/api/messages/#{own.id}/reactions/check"), 404) == "not_found"
    end
  end

  describe "pins: GET /api/rooms/:room/pins, PUT and DELETE /api/messages/:id/pin" do
    test "pins, lists newest pin first, unpins, enforces pin limit, scopes and bad ids", %{
      sam: sam,
      owner: owner,
      general: room,
      token: token
    } do
      {:ok, m1} = Chat.create_message(Scope.for_member(sam), room, %{"body" => "First pin"})
      {:ok, m2} = Chat.create_message(Scope.for_member(sam), room, %{"body" => "Second pin"})

      {:ok, reply} =
        Chat.create_message(Scope.for_member(sam), room, %{
          "body" => "Reply",
          "parent_id" => m1.id
        })

      secret = room_fixture(owner, %{"name" => "Secret Pins", "kind" => "private"})
      {:ok, secret_msg} = Chat.create_message(Scope.for_member(owner), secret, %{"body" => "Shh"})

      {_, pat_ro} = pat_fixture(sam, ["read"], "RO")
      {_, pat_wo} = pat_fixture(sam, ["write"], "WO")

      # Pin m1 then m2
      assert %{"id" => id1} = put_api(token, "/api/messages/#{m1.id}/pin") |> json!(200)
      assert id1 == m1.id
      Process.sleep(5)
      assert %{"id" => id2} = put_api(token, "/api/messages/#{m2.id}/pin") |> json!(200)
      assert id2 == m2.id

      # List pins: newest pin first
      %{"pins" => pins} = get_api(token, "/api/rooms/general/pins") |> json!(200)
      assert Enum.map(pins, & &1["id"]) == [m2.id, m1.id]
      assert hd(pins)["author"]["name"] == "Sam"
      assert is_list(hd(pins)["reactions"])

      # Unpin m2 (idempotent)
      assert %{"id" => ^id2} = delete_api(token, "/api/messages/#{m2.id}/pin") |> json!(200)
      assert %{"id" => ^id2} = delete_api(token, "/api/messages/#{m2.id}/pin") |> json!(200)
      %{"pins" => pins_after} = get_api(token, "/api/rooms/general/pins") |> json!(200)
      assert Enum.map(pins_after, & &1["id"]) == [m1.id]

      # Thread reply cannot be pinned -> 404
      assert error!(put_api(token, "/api/messages/#{reply.id}/pin"), 404) == "not_found"

      # Room caller is not in -> 404
      assert error!(get_api(token, "/api/rooms/#{secret.slug}/pins"), 404) == "not_found"
      assert error!(put_api(token, "/api/messages/#{secret_msg.id}/pin"), 404) == "not_found"

      # Scopes
      assert error!(put_api(pat_ro, "/api/messages/#{m2.id}/pin"), 403) == "insufficient_scope"
      assert error!(delete_api(pat_ro, "/api/messages/#{m1.id}/pin"), 403) == "insufficient_scope"
      assert error!(get_api(pat_wo, "/api/rooms/general/pins"), 403) == "insufficient_scope"

      # Revoked token -> 401
      revoked = revoked_agent_token(sam, room)
      assert error!(get_api(revoked, "/api/rooms/general/pins"), 401) == "unauthorized"
      assert error!(put_api(revoked, "/api/messages/#{m2.id}/pin"), 401) == "unauthorized"

      # Unknown, huge, negative ids -> 404
      for bad <- [@unknown_id, @huge_id, @neg_id] do
        assert error!(put_api(token, "/api/messages/#{bad}/pin"), 404) == "not_found"
        assert error!(delete_api(token, "/api/messages/#{bad}/pin"), 404) == "not_found"
      end
    end
  end

  describe "GET /api/rooms/:room/members" do
    test "lists people, agents with owner object, guest role, and never emails", %{
      sam: sam,
      owner: owner,
      general: room,
      agent: agent,
      token: token
    } do
      guest = member_fixture(%{name: "Gina Guest"})
      Repo.update_all(from(m in Accounts.Member, where: m.id == ^guest.id), set: [role: "guest"])

      secret = room_fixture(owner, %{"name" => "Secret Members", "kind" => "private"})
      {_, pat_wo} = pat_fixture(sam, ["write"], "WO")

      conn = get_api(token, "/api/rooms/general/members")
      %{"members" => members} = json!(conn, 200)

      # Never leaks email addresses
      refute conn.resp_body =~ sam.email
      refute conn.resp_body =~ owner.email
      refute conn.resp_body =~ guest.email
      refute conn.resp_body =~ "email"

      claude = Enum.find(members, &(&1["id"] == agent.id))

      assert claude == %{
               "id" => agent.id,
               "name" => "Claude",
               "kind" => "agent",
               "owner" => %{"id" => sam.id, "name" => "Sam"}
             }

      sam_entry = Enum.find(members, &(&1["id"] == sam.id))
      assert sam_entry == %{"id" => sam.id, "name" => "Sam", "kind" => "person"}

      guest_entry = Enum.find(members, &(&1["id"] == guest.id))

      assert guest_entry == %{
               "id" => guest.id,
               "name" => "Gina Guest",
               "kind" => "person",
               "role" => "guest"
             }

      # Room caller is not in -> 404
      assert error!(get_api(token, "/api/rooms/#{secret.slug}/members"), 404) == "not_found"

      # Token without read -> 403
      assert error!(get_api(pat_wo, "/api/rooms/general/members"), 403) == "insufficient_scope"

      # Revoked token -> 401
      revoked = revoked_agent_token(sam, room)
      assert error!(get_api(revoked, "/api/rooms/general/members"), 401) == "unauthorized"
    end
  end

  describe "GET /api/work/:id and POST /api/work/:id/cancel" do
    test "follows and cancels work requests with proper authorization and bad ids", %{
      sam: sam,
      owner: owner,
      general: room,
      agent: agent,
      token: token
    } do
      other = member_fixture(%{name: "Dana"})
      {:ok, _} = Work.allow_starter(Scope.for_member(sam), agent.id, other.id)
      {:ok, msg} = Chat.create_message(Scope.for_member(other), room, %{"body" => "Run checks"})
      {:ok, req} = Work.ask_to_start(Scope.for_member(other), msg.id, agent.id)

      # Simulate connector progress/machine
      {_, connector_token} = connector_fixture(sam)
      {:ok, conn_rec} = Work.authenticate_connector(connector_token, "mac-studio")
      {:ok, taken, claim} = Work.take(conn_rec, 0)
      {:ok, _} = Work.report_started(conn_rec, taken.id, claim)
      {:ok, _} = Work.report_progress(conn_rec, taken.id, claim, "info", "Running suite")

      {_, sam_rw} = pat_fixture(sam, ["read", "write"], "Sam RW")
      {_, sam_ro} = pat_fixture(sam, ["read"], "Sam RO")
      {_, sam_wo} = pat_fixture(sam, ["write"], "Sam WO")
      {_, other_rw} = pat_fixture(other, ["read", "write"], "Other RW")
      {_, owner_rw} = pat_fixture(owner, ["read", "write"], "Owner RW")

      # Requester, agent, and agent's owner can all follow it
      for tok <- [other_rw, token, sam_rw] do
        body = get_api(tok, "/api/work/#{req.id}") |> json!(200)
        assert body["id"] == req.id
        assert body["status"] == "started"
        assert body["progress"] == "Running suite"
        assert body["machine"] == "mac-studio"
        assert body["reason"] == nil
      end

      # Unrelated person (even workspace owner) cannot see or cancel it
      assert error!(get_api(owner_rw, "/api/work/#{req.id}"), 404) == "not_found"
      assert error!(post_json(owner_rw, "/api/work/#{req.id}/cancel", %{}), 404) == "not_found"

      # Agent itself cannot cancel it
      assert error!(post_json(token, "/api/work/#{req.id}/cancel", %{}), 404) == "not_found"

      # Scope checks
      assert error!(get_api(sam_wo, "/api/work/#{req.id}"), 403) == "insufficient_scope"

      assert error!(post_json(sam_ro, "/api/work/#{req.id}/cancel", %{}), 403) ==
               "insufficient_scope"

      # Agent's owner cancels it -> 200
      cancelled = post_json(sam_rw, "/api/work/#{req.id}/cancel", %{}) |> json!(200)
      assert cancelled["status"] == "cancelled"

      # Already ended -> 422 closed with accurate sentence
      conn_closed = post_json(other_rw, "/api/work/#{req.id}/cancel", %{})
      assert %{"error" => %{"code" => "closed", "message" => msg_text}} = json!(conn_closed, 422)
      assert msg_text =~ "work request"

      # Revoked token -> 401
      revoked = revoked_agent_token(sam, room)
      assert error!(get_api(revoked, "/api/work/#{req.id}"), 401) == "unauthorized"
      assert error!(post_json(revoked, "/api/work/#{req.id}/cancel", %{}), 401) == "unauthorized"

      # Unknown, huge, negative ids -> 404
      for bad <- [@unknown_id, @huge_id, @neg_id] do
        assert error!(get_api(sam_rw, "/api/work/#{bad}"), 404) == "not_found"
        assert error!(post_json(sam_rw, "/api/work/#{bad}/cancel", %{}), 404) == "not_found"
      end
    end
  end

  describe "PATCH /api/messages/:id with personal token" do
    test "allows editing own message with write scope and refuses others, read-only, revoked and bad ids",
         %{sam: sam, owner: owner, general: room} do
      {:ok, own} = Chat.create_message(Scope.for_member(sam), room, %{"body" => "Draft"})
      {:ok, others} = Chat.create_message(Scope.for_member(owner), room, %{"body" => "Olive's"})
      secret = room_fixture(owner, %{"name" => "Secret Edit", "kind" => "private"})
      {:ok, secret_msg} = Chat.create_message(Scope.for_member(owner), secret, %{"body" => "Shh"})

      {_, pat_rw} = pat_fixture(sam, ["read", "write"], "RW")
      {_, pat_ro} = pat_fixture(sam, ["read"], "RO")

      edited = patch_json(pat_rw, "/api/messages/#{own.id}", %{"body" => "Final"}) |> json!(200)
      assert edited["body"] == "Final"
      assert edited["edited_at"]

      assert error!(patch_json(pat_rw, "/api/messages/#{others.id}", %{"body" => "No"}), 404) ==
               "not_found"

      assert error!(patch_json(pat_rw, "/api/messages/#{secret_msg.id}", %{"body" => "No"}), 404) ==
               "not_found"

      assert error!(patch_json(pat_ro, "/api/messages/#{own.id}", %{"body" => "No"}), 403) ==
               "insufficient_scope"

      for bad <- [@unknown_id, @huge_id, @neg_id] do
        assert error!(patch_json(pat_rw, "/api/messages/#{bad}", %{"body" => "No"}), 404) ==
                 "not_found"
      end
    end
  end

  describe "thread parent context in work requests" do
    test "includes the parent message above a thread reply as plain text", %{
      sam: sam,
      general: room,
      agent: agent
    } do
      {:ok, parent} =
        Chat.create_message(Scope.for_member(sam), room, %{"body" => "Deploy plan for @Claude"})

      {:ok, reply} =
        Chat.create_message(Scope.for_member(sam), room, %{
          "body" => "Please check the migration",
          "parent_id" => parent.id
        })

      {:ok, req} = Work.ask_to_start(Scope.for_member(sam), reply.id, agent.id)
      assert req.text =~ "In reply to Sam: Deploy plan for @Claude"
      assert req.text =~ "Please check the migration"
      assert req.text =~ "/rooms/general/threads/#{parent.id}"
      # Parent appears above the reply
      {p_idx, _} = :binary.match(req.text, "In reply to Sam:")
      {r_idx, _} = :binary.match(req.text, "Please check the migration")
      assert p_idx < r_idx

      # Top-level message has no "In reply to" prefix
      {:ok, top_req} = Work.ask_to_start(Scope.for_member(sam), parent.id, agent.id)
      refute top_req.text =~ "In reply to"
    end

    test "omits parent text when the parent message was deleted", %{
      sam: sam,
      general: room,
      agent: agent
    } do
      {:ok, parent} =
        Chat.create_message(Scope.for_member(sam), room, %{"body" => "Secret parent"})

      {:ok, reply} =
        Chat.create_message(Scope.for_member(sam), room, %{
          "body" => "Follow up",
          "parent_id" => parent.id
        })

      {:ok, _} = Chat.delete_message(Scope.for_member(sam), parent.id)
      {:ok, req} = Work.ask_to_start(Scope.for_member(sam), reply.id, agent.id)
      refute req.text =~ "Secret parent"
      refute req.text =~ "In reply to"
      assert req.text =~ "Follow up"
    end
  end
end
