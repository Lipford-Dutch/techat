defmodule Techat.Chat.AroundTest do
  use Techat.DataCase

  alias Techat.Chat
  alias Techat.Accounts.Scope

  setup do
    owner_fixture()
    sam = member_fixture()
    room = room_fixture(sam)
    many_messages(sam, room, 100)

    ids =
      Repo.all(
        from(m in Techat.Chat.Message, where: m.room_id == ^room.id, order_by: m.id, select: m.id)
      )

    %{sam: sam, room: room, ids: ids, scope: Scope.for_member(sam)}
  end

  test "gives 25 each side and says what remains", %{scope: scope, room: room, ids: ids} do
    {:ok, messages, older?, newer?} = Chat.list_messages_around(scope, room, Enum.at(ids, 50))

    assert Enum.map(messages, & &1.id) == Enum.slice(ids, 26..75)
    assert {older?, newer?} == {true, true}
    assert Enum.all?(messages, &Ecto.assoc_loaded?(&1.author))
  end

  test "near either end nothing is left on that side", %{scope: scope, room: room, ids: ids} do
    assert {:ok, first, false, true} = Chat.list_messages_around(scope, room, hd(ids))
    assert hd(first).id == hd(ids)

    assert {:ok, last, true, false} = Chat.list_messages_around(scope, room, List.last(ids))
    assert List.last(last).id == List.last(ids)
  end

  test "an id that is not a message of this room is not found", %{
    scope: scope,
    room: room,
    sam: sam
  } do
    other = message_fixture(sam, room_fixture(sam), "elsewhere")

    for id <- [other.id, 0, -1, "x", nil, 99_999_999, "99999999999999999999"] do
      assert Chat.list_messages_around(scope, room, id) == {:error, :not_found}
    end
  end

  test "a room the member may not read is not found", %{sam: sam} do
    private = room_fixture(sam, %{kind: "private"})
    message = message_fixture(sam, private, "classified")

    assert Chat.list_messages_around(Scope.for_member(member_fixture()), private, message.id) ==
             {:error, :not_found}
  end
end
