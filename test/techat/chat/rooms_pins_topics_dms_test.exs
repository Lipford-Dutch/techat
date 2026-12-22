defmodule Techat.Chat.RoomsPinsTopicsDmsTest do
  use Techat.DataCase

  alias Techat.Accounts.Scope
  alias Techat.Chat

  setup do
    owner_fixture()
    sam = member_fixture(%{"name" => "Sam"})
    lee = member_fixture(%{"name" => "Lee"})
    room = room_fixture(sam)
    %{sam: sam, me: Scope.for_member(sam), other: Scope.for_member(lee), room: room}
  end

  test "pin previews strip Markdown and cut long text", %{sam: sam, me: me, room: room} do
    msg =
      message_fixture(
        sam,
        room,
        "**Important** [release plan](https://example.test/plan) " <>
          String.duplicate("word ", 25)
      )

    {:ok, _} = Chat.pin_message(me, msg.id)
    [pin] = Chat.list_pins(me, room)
    assert pin.author.name == "Sam"
    preview = Techat.Chat.Pins.preview(pin)
    refute preview =~ "**"
    refute preview =~ "["
    assert preview =~ "Important release plan"
    assert String.length(preview) <= 80

    # Only the first non-empty line is shown (never joined with later lines).
    assert Techat.Chat.Pins.preview(%Techat.Chat.Message{
             body: "first line\nsecond line",
             deleted_at: nil,
             uploads: []
           }) == "first line"

    assert Techat.Chat.Pins.preview(%Techat.Chat.Message{
             body: "# Heading\n\nParagraph text",
             deleted_at: nil,
             uploads: []
           }) == "Heading"

    assert Techat.Chat.Pins.preview(%Techat.Chat.Message{
             body: "| a | b |\n|---|---|\n| 1 | 2 |",
             deleted_at: nil,
             uploads: []
           }) == "a b"

    assert Techat.Chat.Pins.preview(%Techat.Chat.Message{
             body: "```elixir\nx = 1\ny = 2\n```",
             deleted_at: nil,
             uploads: []
           }) == "x = 1"

    assert Techat.Chat.Pins.preview(%Techat.Chat.Message{
             body: "---",
             deleted_at: nil,
             uploads: []
           }) == "Pinned message"

    # Files-only and removed messages still render a readable line.
    files_only = %Techat.Chat.Message{
      body: "",
      deleted_at: nil,
      uploads: [%{original_name: "plan.pdf"}, %{original_name: "shot.png"}]
    }

    assert Techat.Chat.Pins.preview(files_only) == "plan.pdf, shot.png"

    removed = %Techat.Chat.Message{
      body: nil,
      deleted_at: DateTime.utc_now(:second),
      uploads: []
    }

    assert Techat.Chat.Pins.preview(removed) == "This message was removed."
  end

  test "room topic validates length, single line, permissions, and API/MCP shape", %{
    me: me,
    other: other,
    room: room
  } do
    assert is_nil(room.topic)
    assert TechatWeb.Api.JSON.room(room).topic == nil

    assert {:ok, updated} =
             Chat.rename_room(me, room.id, %{"name" => room.name, "topic" => "  Deployments  "})

    assert updated.topic == "Deployments"
    assert TechatWeb.Api.JSON.room(updated).topic == "Deployments"

    # Non-manager cannot edit topic.
    assert {:error, :not_allowed} =
             Chat.rename_room(other, room.id, %{"name" => room.name, "topic" => "Nope"})

    # Over 200 chars or multi-line rejected.
    assert {:error, %Ecto.Changeset{}} =
             Chat.rename_room(me, room.id, %{
               "name" => room.name,
               "topic" => String.duplicate("a", 201)
             })

    assert {:error, %Ecto.Changeset{}} =
             Chat.rename_room(me, room.id, %{"name" => room.name, "topic" => "line1\nline2"})

    assert {:error, %Ecto.Changeset{}} =
             Chat.rename_room(me, room.id, %{
               "name" => room.name,
               "topic" => "line1\u2028line2"
             })

    assert {:error, %Ecto.Changeset{}} =
             Chat.rename_room(me, room.id, %{
               "name" => room.name,
               "topic" => "line1\u2029line2"
             })

    # Blank clears to nil.
    assert {:ok, cleared} =
             Chat.rename_room(me, room.id, %{"name" => room.name, "topic" => "   "})

    assert is_nil(cleared.topic)

    # A topic of format characters alone shows nothing, so it is no topic;
    # one with something visible keeps its joiners (emoji need them).
    for invisible <- ["\u200b\u200b", "\u2060", "\u00ad\u200b", "\ufeff \u200c", "\u2061"] do
      assert {:ok, %{topic: nil}} =
               Chat.rename_room(me, room.id, %{"name" => room.name, "topic" => invisible}),
             inspect(invisible)
    end

    family = "\u{1F468}\u200d\u{1F469}\u200d\u{1F467} picnic"

    assert {:ok, %{topic: ^family}} =
             Chat.rename_room(me, room.id, %{"name" => room.name, "topic" => "\u200b" <> family})

    # Direct message cannot be managed / given a topic.
    {:ok, dm} = Chat.start_direct(me, [other.member.id])
    assert {:error, :not_allowed} = Chat.rename_room(me, dm.id, %{"name" => "x", "topic" => "y"})

    # OpenAPI schema and MCP list_rooms include topic.
    spec = TechatWeb.Api.OpenAPI.spec()
    assert Map.has_key?(spec["components"]["schemas"]["Room"]["properties"], "topic")

    {:ok, agent, _token} = Techat.Accounts.Agents.add_agent(me, %{"name" => "Claude"})
    {:ok, _} = Techat.Accounts.Agents.add_to_room(me, agent.id, room.id)
    {:ok, _} = Chat.rename_room(me, room.id, %{"name" => room.name, "topic" => "Ops updates"})
    agent_scope = Scope.for_member(agent)

    assert {:ok, text, %{rooms: [api_room]}} =
             TechatWeb.Mcp.Tools.call(agent_scope, "list_rooms", %{})

    assert api_room.topic == "Ops updates"
    assert text =~ "Ops updates"
  end

  test "direct messages sort by last message and close-then-return per member", %{
    sam: sam,
    me: me,
    other: other
  } do
    kai = member_fixture(%{"name" => "Kai"})
    {:ok, dm_lee} = Chat.start_direct(me, [other.member.id])
    {:ok, dm_kai} = Chat.start_direct(me, [kai.id])

    # With no messages, newer DM comes first.
    assert Enum.map(Chat.list_my_direct(me), & &1.id) == [dm_kai.id, dm_lee.id]

    # Posting in the older DM moves it ahead of the empty DM; a newer message in
    # the other DM in the same second moves that one to the top.
    message_fixture(sam, dm_lee, "ping Lee")
    assert Enum.map(Chat.list_my_direct(me), & &1.id) == [dm_lee.id, dm_kai.id]

    message_fixture(sam, dm_kai, "ping Kai same second")
    assert Enum.map(Chat.list_my_direct(me), & &1.id) == [dm_kai.id, dm_lee.id]

    # Closing hides it only for the acting member, leaves it out of unread totals
    # while closed, and does not mark anything read.
    message_fixture(other.member, dm_lee, "unread before close")
    assert Chat.unread_counts(me)[dm_lee.id].messages == 1
    assert {:ok, _} = Chat.close_direct(me, dm_lee.id)
    assert Enum.map(Chat.list_my_direct(me), & &1.id) == [dm_kai.id]
    assert Enum.map(Chat.list_my_direct(other), & &1.id) == [dm_lee.id]
    refute Map.has_key?(Chat.unread_counts(me), dm_lee.id)

    # A new message brings it back with both unread messages counted.
    message_fixture(other.member, dm_lee, "back again")
    assert Enum.map(Chat.list_my_direct(me), & &1.id) == [dm_lee.id, dm_kai.id]
    assert Chat.unread_counts(me)[dm_lee.id].messages == 2

    # Closing again and reopening via start_direct brings it back with its unread count intact.
    assert {:ok, _} = Chat.close_direct(me, dm_lee.id)
    assert Enum.map(Chat.list_my_direct(me), & &1.id) == [dm_kai.id]
    refute Map.has_key?(Chat.unread_counts(me), dm_lee.id)
    assert {:ok, _} = Chat.start_direct(me, [other.member.id])
    assert Enum.map(Chat.list_my_direct(me), & &1.id) == [dm_lee.id, dm_kai.id]
    assert Chat.unread_counts(me)[dm_lee.id].messages == 2

    # Closing again and opening directly (mark_viewed) brings it back too.
    assert {:ok, _} = Chat.close_direct(me, dm_lee.id)
    assert Enum.map(Chat.list_my_direct(me), & &1.id) == [dm_kai.id]
    :ok = Chat.mark_viewed(me, dm_lee)
    assert Enum.map(Chat.list_my_direct(me), & &1.id) == [dm_lee.id, dm_kai.id]
    assert Chat.unread_counts(me)[dm_lee.id].messages == 2
  end
end
