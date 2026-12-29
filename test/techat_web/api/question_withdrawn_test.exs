defmodule TechatWeb.Api.QuestionWithdrawnTest do
  @moduledoc """
  An agent always learns how its own question ended, through the API and
  through MCP, even once it may no longer read the room (decision 140):
  the status, the times and `withdrawn_reason` always; the answer's text
  and author only while the room is still available to it. Another
  agent's question stays 404; a revoked agent's token no longer works.
  """
  use TechatWeb.ApiCase

  import TechatWeb.McpCase

  alias Techat.{Chat, Questions}
  alias Techat.Accounts.{Admin, Agents}

  # A private room of Sam's with Lee in it and Sam's agent added.
  setup %{sam: sam, agent: agent} do
    lee = member_fixture(%{name: "Lee"})
    room = room_fixture(sam, %{name: "Backroom", kind: "private"})
    {:ok, _} = Chat.add_member(Scope.for_member(sam), room.id, lee.id)
    {:ok, _} = Agents.add_to_room(Scope.for_member(sam), agent.id, room.id)
    %{lee: lee, room: room}
  end

  defp ask!(token, room, to) do
    json!(
      post_json(token, "/api/rooms/#{room.slug}/questions", %{"body" => "Ship?", "to" => to}),
      201
    )
  end

  defp check(token, id), do: json!(get_api(token, "/api/questions/#{id}"), 200)

  defp check_mcp(token, id),
    do: token |> call_tool("check_answer", %{"question_id" => id}) |> tool_ok!()

  test "taken out of the room: withdrawn, agent_removed, room no longer available",
       %{token: token, sam: sam, agent: agent, lee: lee, room: room} do
    q = ask!(token, room, lee.id)
    {:ok, _} = Agents.remove_from_room(Scope.for_member(sam), agent.id, room.id)

    s = check(token, q["id"])
    assert s["status"] == "withdrawn"
    assert s["withdrawn_reason"] == "agent_removed"
    assert s["room_available"] == false
    assert s["closed_at"]
    assert s["answer"] == nil

    {text, m} = check_mcp(token, q["id"])
    assert m["withdrawn_reason"] == "agent_removed"

    assert text =~
             "was withdrawn, so it will not be answered. The agent was taken out of the room."

    assert text =~ "no longer available to you"
  end

  test "the person asked left a private room the agent is still in",
       %{token: token, lee: lee, room: room} do
    q = ask!(token, room, lee.id)
    {:ok, _} = Chat.leave_room(Scope.for_member(lee), room.id)

    s = check(token, q["id"])

    assert {s["status"], s["withdrawn_reason"], s["room_available"]} ==
             {"withdrawn", "asked_left", true}

    {text, _} = check_mcp(token, q["id"])
    assert text =~ "The person asked left the room."
  end

  test "the owner, asked, leaves the private room: the agent goes too and still learns why",
       %{token: token, sam: sam, room: room} do
    q = ask!(token, room, sam.id)
    {:ok, _} = Chat.leave_room(Scope.for_member(sam), room.id)

    s = check(token, q["id"])

    assert {s["status"], s["withdrawn_reason"], s["room_available"]} ==
             {"withdrawn", "asked_left", false}

    {text, _} = check_mcp(token, q["id"])
    assert text =~ "The person asked left the room."
    assert text =~ "no longer available to you"
  end

  test "answered, then taken out: the answer's time stays, its text and author do not",
       %{token: token, sam: sam, agent: agent, lee: lee, room: room} do
    q = ask!(token, room, lee.id)

    {:ok, reply} =
      Chat.create_message(Scope.for_member(lee), room, %{
        "body" => "Secret answer",
        "parent_id" => q["message_id"]
      })

    assert check(token, q["id"])["answer"]["body"] == "Secret answer"
    {:ok, _} = Agents.remove_from_room(Scope.for_member(sam), agent.id, room.id)

    s = check(token, q["id"])
    assert s["status"] == "answered"
    assert s["room_available"] == false
    assert s["answer"]["message_id"] == reply.id
    assert s["answer"]["created_at"]
    assert s["answer"]["body"] == nil
    assert s["answer"]["author"] == nil
    refute inspect(s) =~ "Secret answer"

    {text, _} = check_mcp(token, q["id"])
    assert text =~ "no longer available to you, so the answer is not shown"
    refute text =~ "Secret answer"
    refute text =~ "Lee"
  end

  test "a wait in flight returns at once when the question is withdrawn",
       %{token: token, sam: sam, agent: agent, lee: lee, room: room} do
    q = ask!(token, room, lee.id)

    waiter =
      Task.async(fn ->
        {us, conn} = :timer.tc(fn -> get_api(token, "/api/questions/#{q["id"]}?wait=25") end)
        {div(us, 1000), conn}
      end)

    # Let the wait subscribe before withdrawing.
    assert_waiting(waiter, {Techat.Questions, :wait_closed, 2})
    {:ok, _} = Agents.remove_from_room(Scope.for_member(sam), agent.id, room.id)

    {ms, conn} = Task.await(waiter, 10_000)
    assert ms < 5_000
    s = json!(conn, 200)
    assert {s["status"], s["withdrawn_reason"]} == {"withdrawn", "agent_removed"}
  end

  test "another agent's question is still 404 by API and by MCP",
       %{token: token, lee: lee, room: room, sam: sam} do
    q = ask!(token, room, lee.id)
    {_other, other_token} = agent_fixture(sam, %{name: "Codex"})

    assert error!(get_api(other_token, "/api/questions/#{q["id"]}"), 404) == "not_found"

    assert tool_error!(call_tool(other_token, "check_answer", %{"question_id" => q["id"]})) =~
             "Nothing is there"
  end

  test "revoked, or its owner deactivated: the token no longer works",
       %{token: token, owner: owner, sam: sam, agent: agent, lee: lee, room: room} do
    q = ask!(token, room, lee.id)
    {:ok, _} = Agents.revoke_agent(Scope.for_member(sam), agent.id)
    assert error!(get_api(token, "/api/questions/#{q["id"]}"), 401) == "unauthorized"

    {agent2, token2} = agent_fixture(sam, %{name: "Codex", rooms: [room]})
    q2 = ask!(token2, room, lee.id)
    {:ok, _} = Admin.deactivate_member(Scope.for_member(owner), sam.id)
    assert error!(get_api(token2, "/api/questions/#{q2["id"]}"), 401) == "unauthorized"

    assert {:ok, %{withdrawn_reason: "owner_deactivated"}} =
             Questions.get_question(Scope.for_member(agent2), q2["id"])
  end

  test "archiving a room withdraws its waiting questions and announces them",
       %{token: token, sam: sam, lee: lee, room: room} do
    q = ask!(token, room, lee.id)
    assert Questions.count_waiting_on_me(Scope.for_member(lee)) == 1

    waiter =
      Task.async(fn ->
        {us, conn} = :timer.tc(fn -> get_api(token, "/api/questions/#{q["id"]}?wait=25") end)
        {div(us, 1000), conn}
      end)

    assert_waiting(waiter, {Techat.Questions, :wait_closed, 2})
    {:ok, _} = Chat.archive_room(Scope.for_member(sam), room.id)

    {ms, conn} = Task.await(waiter, 10_000)
    assert ms < 5_000
    s = json!(conn, 200)

    assert {s["status"], s["withdrawn_reason"], s["room_available"]} ==
             {"withdrawn", "room_archived", true}

    {text, m} = check_mcp(token, q["id"])
    assert m["withdrawn_reason"] == "room_archived"
    assert text =~ "The room was archived."
    assert Questions.count_waiting_on_me(Scope.for_member(lee)) == 0
  end
end
