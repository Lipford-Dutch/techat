defmodule Techat.Chat.RoomFeaturesTest do
  use Techat.DataCase
  alias Techat.Chat
  alias Techat.Accounts.Scope

  setup do
    owner_fixture()
    sam = member_fixture(%{"name" => "Sam"})
    lee = member_fixture(%{"name" => "Lee"})
    room = room_fixture(sam)
    %{sam: sam, me: Scope.for_member(sam), other: Scope.for_member(lee), room: room}
  end

  test "levels apply only to one's membership and filter unread totals", %{
    sam: sam,
    other: other,
    room: room
  } do
    assert {:error, :not_joined} = Chat.set_notification_level(other, room, "muted")
    {:ok, _} = Chat.join_room(other, room.id)
    message_fixture(sam, room, "hello")
    message_fixture(sam, room, "hello @Lee")
    assert Chat.unread_counts(other)[room.id].messages == 2
    assert {:error, %Ecto.Changeset{}} = Chat.set_notification_level(other, room, "sometimes")
    assert {:ok, _} = Chat.set_notification_level(other, room, "mentions")
    assert Chat.unread_counts(other)[room.id] == %{messages: 1, mentions: 1}
    assert {:ok, _} = Chat.set_notification_level(other, room, "muted")
    assert Chat.notification_levels(other)[room.id] == "muted"
    refute Chat.unread_counts(other)[room.id]
    assert {:ok, _} = Chat.set_notification_level(other, room, "all")
    assert Chat.unread_counts(other)[room.id].messages == 2
  end

  test "pins require posting rights, disappear on removal and exclude replies", %{
    sam: sam,
    me: me,
    other: other,
    room: room
  } do
    msg = message_fixture(sam, room, "pin this")
    assert {:error, :not_joined} = Chat.pin_message(other, msg.id)
    {:ok, reply} = Chat.create_message(me, room, %{"body" => "reply", "parent_id" => msg.id})
    assert {:error, :not_found} = Chat.pin_message(me, reply.id)
    Chat.subscribe_room(me, room)
    assert {:ok, pinned} = Chat.pin_message(me, msg.id)
    assert pinned.pinned_by_id == sam.id
    assert_receive {:pins_changed, _}
    assert {:error, :not_joined} = Chat.unpin_message(other, msg.id)
    assert {:ok, %{pinned_at: nil, pinned_by_id: nil}} = Chat.delete_message(me, msg.id)
    assert [] == Chat.list_pins(me, room)
    assert {:error, :not_found} = Chat.pin_message(me, msg.id)
  end

  test "five pins per room, isolated and read-only after archive", %{
    sam: sam,
    me: me,
    other: other
  } do
    room = room_fixture(sam, %{kind: "private"})
    [extra | messages] = for n <- 1..6, do: message_fixture(sam, room, "note #{n}")
    for m <- messages, do: assert({:ok, _} = Chat.pin_message(me, m.id))
    assert {:error, :pin_limit} = Chat.pin_message(me, extra.id)
    assert {:ok, _} = Chat.unpin_message(me, hd(messages).id)
    assert {:ok, _} = Chat.pin_message(me, extra.id)
    assert length(Chat.list_pins(me, room)) == 5
    assert Chat.list_pins(other, room) == []
    assert {:error, :not_found} = Chat.unpin_message(other, extra.id)
    assert {:error, :not_found} = Chat.set_notification_level(other, room, "all")
    {:ok, _} = Chat.archive_room(me, room.id)
    assert {:error, :archived} = Chat.unpin_message(me, extra.id)
  end
end
