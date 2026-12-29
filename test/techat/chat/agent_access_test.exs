defmodule Techat.Chat.AgentAccessTest do
  @moduledoc """
  The access rule for agents (docs/PLAN.md decision 66): an agent reads,
  lists, pages, subscribes to and posts in only the rooms it was added to,
  open rooms included, and never a direct message. Every function that
  takes a room goes through `Techat.Chat.Access`, so each is checked here.
  """
  use Techat.DataCase

  alias Techat.Chat
  alias Techat.Accounts.{Agents, Scope}

  defp scope(member), do: Scope.for_member(member)

  setup do
    owner = owner_fixture(%{name: "Olive"})
    sam = member_fixture(%{name: "Sam"})
    {:ok, general} = Chat.get_room(scope(sam), "general")
    open = room_fixture(sam, %{name: "Open room", kind: "open"})
    private = room_fixture(sam, %{name: "Private room", kind: "private"})
    {:ok, direct} = Chat.start_direct(scope(sam), [owner.id])
    {agent, _} = agent_fixture(sam, rooms: [general])

    rooms = %{open: open, private: private, direct: direct}

    messages =
      Map.new(rooms, fn {key, room} -> {key, message_fixture(sam, room, "In #{key} @Sam")} end)

    replies =
      Map.new(messages, fn {key, parent} ->
        {:ok, reply} =
          Chat.create_message(scope(sam), rooms[key], %{
            "body" => "Reply",
            "parent_id" => parent.id
          })

        {key, reply}
      end)

    %{
      owner: owner,
      sam: sam,
      agent: agent,
      general: general,
      rooms: rooms,
      messages: messages,
      replies: replies
    }
  end

  test "a person may still read an open room before joining it", %{owner: owner, rooms: r} do
    assert :ok = Chat.Access.check_read(scope(owner), r.open)
  end

  test "the agent may read and post in the room it was added to",
       %{agent: agent, general: general} do
    a = scope(agent)
    assert {:ok, _} = Chat.get_room(a, "general")
    assert :ok = Chat.check_post(a, general)
    assert {:ok, _} = Chat.create_message(a, general, %{"body" => "Hello"})
    assert [%{slug: "general"}] = Chat.list_my_rooms(a)
  end

  for kind <- [:open, :private, :direct] do
    @kind kind
    test "every read of a #{kind} room the agent was not added to is not found", ctx do
      a = scope(ctx.agent)
      room = ctx.rooms[@kind]
      message = ctx.messages[@kind]
      reply = ctx.replies[@kind]

      assert {:error, :not_found} = Chat.Access.check_read(a, room)
      assert {:error, :not_found} = Chat.check_post(a, room)
      refute Chat.can_read?(a, room)
      assert {:error, :not_found} = Chat.get_room(a, room.slug)
      assert {:error, :not_found} = Chat.get_room_by_id(a, room.id)
      assert {:error, :not_found} = Chat.list_messages(a, room)
      assert {:error, :not_found} = Chat.list_messages(a, room, before: message.id + 10)
      assert {:error, :not_found} = Chat.list_messages_after(a, room, 0)
      assert {:error, :not_found} = Chat.catch_up(a, room, message.id)
      assert {:error, :not_found} = Chat.get_message(a, message.id)
      assert {:error, :not_found} = Chat.get_message(a, reply.id)
      assert Chat.previous_message(a, reply) == nil
      assert {:error, :not_found} = Chat.get_thread(a, room, message.id)
      assert {:error, :not_found} = Chat.list_replies(a, message)
      assert {:error, :not_found} = Chat.follow_thread(a, message.id)
      assert {:error, :not_found} = Chat.subscribe_room(a, room)
      assert {:error, :not_found} = Chat.subscribe_typing(a, room)
      assert {:error, :not_found} = Chat.typing(a, room)
      assert {:error, :not_found} = Chat.room_label(a, room)
      assert {:error, :not_found} = Chat.new_line(a, room, message.id)
      assert {:error, :not_found} = Chat.create_message(a, room, %{"body" => "Hi"})

      assert {:error, :not_found} =
               Chat.create_message(a, room, %{"body" => "Hi", "parent_id" => message.id})

      assert Chat.subscribe_activity(a, [room.id]) == []
      assert Chat.list_room_members(a, room) == []
      assert Chat.search_room_members(a, room, "S") == []
      refute Enum.any?(Chat.list_my_rooms(a), &(&1.id == room.id))
      refute Enum.any?(Chat.list_archived_rooms(a), &(&1.id == room.id))
      {rooms, _joined, _more} = Chat.list_open_rooms(a)
      refute Enum.any?(rooms, &(&1.id == room.id))
      assert Chat.unread_counts(a) |> Map.has_key?(room.id) == false
    end
  end

  test "search finds only messages in rooms the agent was added to, open rooms included",
       %{sam: sam, owner: owner, agent: agent, general: g, rooms: r} do
    message_fixture(sam, g, "zebra in general")

    for {_kind, room} <- r, do: message_fixture(sam, room, "zebra elsewhere")

    assert {:ok, %{results: [found]}} = Techat.Search.search(scope(agent), "zebra")
    assert found.room_id == g.id

    assert {:ok, %{results: []}} = Techat.Search.search(scope(agent), "zebra", room: r.open)
    # A person still finds the open room's message without joining it.
    assert {:ok, %{results: results}} = Techat.Search.search(scope(owner), "zebra")
    assert Enum.any?(results, &(&1.room_id == r.open.id))
  end

  test "an agent never sees a direct message, even listed", %{agent: agent} do
    assert Chat.list_my_direct(scope(agent)) == []
  end

  # Agents.add_to_room refuses a direct message; this proves Access refuses
  # one on its own, should a membership row for an agent ever get there.
  test "a membership row on a direct message still gives the agent nothing",
       %{sam: sam, agent: agent, rooms: r, messages: m} do
    Techat.Repo.insert!(%Techat.Chat.Membership{room_id: r.direct.id, member_id: agent.id})
    message_fixture(sam, r.direct, "zebra in direct")
    a = scope(agent)

    assert {:error, :not_found} = Chat.Access.check_read(a, r.direct)
    assert {:error, :not_found} = Chat.check_post(a, r.direct)
    assert {:error, :not_found} = Chat.get_room(a, r.direct.slug)
    assert {:error, :not_found} = Chat.list_messages(a, r.direct)
    assert {:error, :not_found} = Chat.get_message(a, m.direct.id)
    refute Enum.any?(Chat.list_my_rooms(a), &(&1.id == r.direct.id))
    assert Chat.list_my_direct(a) == []
    assert {:ok, %{results: []}} = Techat.Search.search(a, "zebra")
  end

  test "an archived room it was added to stays readable but not postable",
       %{sam: sam, agent: agent} do
    room = room_fixture(sam, %{name: "Later archived"})
    {:ok, _} = Agents.add_to_room(scope(sam), agent.id, room.id)
    {:ok, _} = Chat.archive_room(scope(sam), room.id)

    assert :ok = Chat.Access.check_read(scope(agent), room)
    assert {:error, :archived} = Chat.check_post(scope(agent), room)
  end

  test "a revoked agent reads and posts nowhere", %{sam: sam, agent: agent, general: g} do
    {:ok, _} = Agents.revoke_agent(scope(sam), agent.id)
    assert {:error, :not_found} = Chat.Access.check_read(scope(agent), g)
    assert Chat.list_my_rooms(scope(agent)) == []
  end

  test "the agent's posts mention people by @Name", %{sam: sam, agent: agent, general: g} do
    {:ok, message} = Chat.create_message(scope(agent), g, %{"body" => "Done, @Sam"})
    assert message.mention_ids == [sam.id]
  end
end
