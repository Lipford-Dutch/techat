defmodule Techat.Accounts.AgentMembershipTest do
  @moduledoc """
  The one rule for agents in rooms: an agent is a member of a room only
  while its own owner is. Every way a membership is made goes through
  `Techat.Chat.Memberships.insert_membership/2`, which checks it; every way
  an owner loses a room takes the agent out (or, for a deactivated owner,
  stops its token). A query over the fixtures checks the invariant holds.
  """
  use Techat.DataCase

  alias Techat.{Chat, Questions}
  alias Techat.Accounts.{Admin, Agents, Scope}
  alias Techat.Chat.Memberships

  defp scope(member), do: Scope.for_member(member)

  # Agent memberships whose agent's owner is not a member of that room.
  defp orphans do
    Repo.query!("""
    SELECT m.room_id, m.member_id FROM memberships m
    JOIN members a ON a.id = m.member_id AND a.kind = 'agent'
    WHERE NOT EXISTS (SELECT 1 FROM memberships o
                      WHERE o.room_id = m.room_id AND o.member_id = a.owner_id)
    """).rows
  end

  setup do
    owner = owner_fixture(%{name: "Olive"})
    sam = member_fixture(%{name: "Sam"})
    lee = member_fixture(%{name: "Lee"})
    {agent, token} = agent_fixture(sam, %{name: "Claude"})
    %{owner: owner, sam: sam, lee: lee, agent: agent, token: token}
  end

  test "the install's owner cannot put someone else's agent in a private room its owner is not in",
       %{owner: owner, agent: agent} do
    secret = room_fixture(owner, %{name: "Owner only", kind: "private"})
    assert {:error, :not_found} = Agents.add_to_room(scope(owner), agent.id, secret.id)
    assert {:error, :not_found} = Chat.get_room(scope(agent), secret.slug)
    assert orphans() == []
  end

  test "the membership insert itself refuses an agent whose owner is not in the room",
       %{lee: lee, agent: agent} do
    room = room_fixture(lee, %{name: "Lee's"})
    assert {:error, :not_found} = Memberships.insert_membership(room.id, agent.id)
    assert {:error, :not_found} = Chat.get_room(scope(agent), room.slug)
    assert orphans() == []
  end

  test "every way to make a membership keeps the rule", %{
    owner: owner,
    sam: sam,
    lee: lee,
    agent: agent
  } do
    open = room_fixture(lee, %{name: "Open"})
    private = room_fixture(lee, %{name: "Private", kind: "private"})

    # An agent never joins, is never added as a member, never starts a DM.
    assert {:error, _} = Chat.join_room(scope(agent), open.id)
    assert {:error, _} = Chat.add_member(scope(lee), private.id, agent.id)
    assert {:error, _} = Chat.start_direct(scope(sam), [agent.id])
    # Nobody else adds it, not even the install's owner in a room they are in.
    {:ok, _} = Chat.join_room(scope(owner), open.id)
    assert {:error, :not_found} = Agents.add_to_room(scope(owner), agent.id, open.id)
    assert {:error, :not_found} = Agents.add_to_room(scope(lee), agent.id, open.id)
    # Its owner, only after joining.
    assert {:error, :not_joined} = Agents.add_to_room(scope(sam), agent.id, open.id)
    {:ok, _} = Chat.join_room(scope(sam), open.id)
    assert {:ok, _} = Agents.add_to_room(scope(sam), agent.id, open.id)
    # A new person arriving by default joins no agent anywhere.
    _new = member_fixture(%{name: "New"})
    assert orphans() == []
  end

  test "an owner who leaves takes the agent out, and its token no longer reads the room",
       %{sam: sam, lee: lee, agent: agent, token: token} do
    room = room_fixture(lee, %{name: "Shared", kind: "private"})
    {:ok, _} = Chat.add_member(scope(lee), room.id, sam.id)
    {:ok, _} = Agents.add_to_room(scope(sam), agent.id, room.id)
    assert {:ok, %{agent: a}} = Agents.authenticate(token)
    assert {:ok, _} = Chat.get_room(scope(a), room.slug)

    {:ok, _} = Chat.leave_room(scope(sam), room.id)
    {:ok, %{agent: a}} = Agents.authenticate(token)
    assert {:error, :not_found} = Chat.get_room(scope(a), room.slug)
    assert orphans() == []
  end

  test "a deactivated owner's agent reads nothing, and its token is refused",
       %{owner: owner, sam: sam, agent: agent, token: token} do
    {:ok, general} = Chat.get_room(scope(sam), "general")
    {:ok, _} = Agents.add_to_room(scope(sam), agent.id, general.id)
    {:ok, _} = Admin.deactivate_member(scope(owner), sam.id)

    assert Agents.authenticate(token) == :error
    assert {:error, :not_found} = Chat.get_room(scope(agent), "general")
    assert orphans() == []
  end

  test "the agent's owner removes it from a room they can no longer read",
       %{sam: sam, agent: agent} do
    room = room_fixture(sam, %{name: "Mine", kind: "private"})
    {:ok, _} = Agents.add_to_room(scope(sam), agent.id, room.id)
    # Its owner's membership goes by some other path; the owner can still
    # take the agent out.
    Repo.delete_all(
      from(m in Techat.Chat.Membership, where: m.room_id == ^room.id and m.member_id == ^sam.id)
    )

    assert {:ok, _} = Agents.remove_from_room(scope(sam), agent.id, room.id)
    assert orphans() == []
  end

  test "the install's owner removes only from rooms they can read",
       %{owner: owner, sam: sam, agent: agent} do
    room = room_fixture(sam, %{name: "Sam private", kind: "private"})
    {:ok, _} = Agents.add_to_room(scope(sam), agent.id, room.id)

    assert {:error, :not_found} = Agents.remove_from_room(scope(owner), agent.id, room.id)
    refute Enum.any?(Agents.list_agent_rooms(scope(owner), agent), &(&1.id == room.id))
    assert Enum.any?(Agents.list_agent_rooms(scope(sam), agent), &(&1.id == room.id))
  end

  describe "waiting questions are withdrawn when they can no longer be answered" do
    setup %{sam: sam, lee: lee, agent: agent} do
      room = room_fixture(sam, %{name: "Ask here"})
      {:ok, _} = Chat.join_room(scope(lee), room.id)
      {:ok, _} = Agents.add_to_room(scope(sam), agent.id, room.id)
      %{room: room}
    end

    defp status(agent, q) do
      # Read as the database has it: the agent may no longer read the room.
      q = Repo.get!(Techat.Questions.Question, q.id)
      _ = agent
      {q.status, q.withdrawn_reason}
    end

    test "the agent is taken out of the room", %{sam: sam, lee: lee, agent: agent, room: room} do
      {:ok, q} = Questions.ask(scope(agent), room, %{"body" => "?", "to" => lee.id})
      {:ok, _} = Agents.remove_from_room(scope(sam), agent.id, room.id)
      assert status(agent, q) == {"withdrawn", "agent_removed"}
    end

    test "the agent's owner leaves the room", %{sam: sam, lee: lee, agent: agent, room: room} do
      {:ok, q} = Questions.ask(scope(agent), room, %{"body" => "?", "to" => lee.id})
      {:ok, _} = Chat.leave_room(scope(sam), room.id)
      assert status(agent, q) == {"withdrawn", "agent_removed"}
    end

    test "the person asked leaves the room", %{lee: lee, agent: agent, room: room} do
      {:ok, q} = Questions.ask(scope(agent), room, %{"body" => "?", "to" => lee.id})
      {:ok, _} = Chat.leave_room(scope(lee), room.id)
      assert status(agent, q) == {"withdrawn", "asked_left"}
      assert {:ok, %{withdrawn_reason: "asked_left"}} = Questions.get_question(scope(agent), q.id)
    end

    test "the person asked is deactivated", %{owner: owner, lee: lee, agent: agent, room: room} do
      {:ok, q} = Questions.ask(scope(agent), room, %{"body" => "?", "to" => lee.id})
      {:ok, _} = Admin.deactivate_member(scope(owner), lee.id)
      assert status(agent, q) == {"withdrawn", "asked_deactivated"}
    end

    test "the agent's owner is deactivated", %{
      owner: owner,
      sam: sam,
      lee: lee,
      agent: agent,
      room: room
    } do
      {:ok, q} = Questions.ask(scope(agent), room, %{"body" => "?", "to" => lee.id})
      {:ok, _} = Admin.deactivate_member(scope(owner), sam.id)
      assert status(agent, q) == {"withdrawn", "owner_deactivated"}
    end

    test "the agent is revoked", %{sam: sam, lee: lee, agent: agent, room: room} do
      {:ok, q} = Questions.ask(scope(agent), room, %{"body" => "?", "to" => lee.id})
      {:ok, _} = Agents.revoke_agent(scope(sam), agent.id)
      assert status(agent, q) == {"withdrawn", "agent_revoked"}
    end

    test "a question somewhere else is left alone", %{
      sam: sam,
      lee: lee,
      agent: agent,
      room: room
    } do
      {:ok, general} = Chat.get_room(scope(sam), "general")
      {:ok, _} = Agents.add_to_room(scope(sam), agent.id, general.id)
      {:ok, q} = Questions.ask(scope(agent), general, %{"body" => "?", "to" => lee.id})
      {:ok, _} = Agents.remove_from_room(scope(sam), agent.id, room.id)
      assert status(agent, q) == {"waiting", nil}
    end
  end
end
