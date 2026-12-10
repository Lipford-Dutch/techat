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

  describe "everything a message shows comes with it" do
    setup %{sam: sam, scope: scope} do
      room = room_fixture(sam, %{name: "Shown"})
      {agent, _} = agent_fixture(sam, %{name: "Claude", rooms: [room]})
      {:ok, question} = Techat.Questions.ask(Scope.for_member(agent), room, %{"body" => "Ship?"})

      {:ok, with_file} =
        Chat.create_message(scope, room, %{"body" => "a file"}, [temp_file("x", "notes.txt")])

      file = fn parent ->
        {:ok, reply} =
          Chat.create_message(
            Scope.for_member(agent),
            room,
            %{"body" => "a reply", "parent_id" => parent.id},
            [temp_file("x", "reply.txt")]
          )

        reply
      end

      replies = for _ <- 1..3, do: file.(with_file)
      %{room: room, question: question, with_file: with_file, replies: replies}
    end

    defp assert_shown(message) do
      for assoc <- [:author, :uploads, :question, :work_requests, :mentions],
          do: assert(Ecto.assoc_loaded?(Map.fetch!(message, assoc)), "#{assoc}")

      assert Ecto.assoc_loaded?(message.author.owner)
    end

    test "around a message and after one", %{
      scope: scope,
      room: room,
      question: question,
      with_file: with_file
    } do
      {:ok, around, _, _} = Chat.list_messages_around(scope, room, question.message_id)
      {:ok, after_first, _} = Chat.list_messages_after(scope, room, question.message_id - 1)

      for messages <- [around, after_first] do
        Enum.each(messages, &assert_shown/1)
        asked = Enum.find(messages, &(&1.id == question.message_id))
        assert asked.question.id == question.id
        assert asked.author.owner.id == scope.member.id

        assert [%{original_name: "notes.txt"}] =
                 Enum.find(messages, &(&1.id == with_file.id)).uploads
      end
    end

    test "around a reply and after one", %{
      scope: scope,
      with_file: parent,
      replies: [first, second, third]
    } do
      {:ok, around, _, _} = Chat.list_replies_around(scope, parent, second.id)
      {:ok, later, _} = Chat.list_replies_after(scope, parent, first.id)

      assert Enum.map(around, & &1.id) == [first.id, second.id, third.id]
      assert Enum.map(later, & &1.id) == [second.id, third.id]

      for reply <- around ++ later do
        assert_shown(reply)
        assert [%{original_name: "reply.txt"}] = reply.uploads
        assert reply.author.owner.id == scope.member.id
      end
    end
  end
end
