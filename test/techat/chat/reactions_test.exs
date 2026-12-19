defmodule Techat.Chat.ReactionsTest do
  use Techat.DataCase

  alias Techat.{Chat, Repo}
  alias Techat.Chat.{Events, Reaction}
  alias Techat.Accounts.Scope

  defp scope(member), do: Scope.for_member(member)

  setup do
    owner = owner_fixture(%{"name" => "Olive Owner"})
    sam = member_fixture(%{"name" => "Sam"})
    rae = member_fixture(%{"name" => "Rae"})
    {:ok, general} = Chat.get_room(scope(sam), "general")
    %{owner: owner, sam: sam, rae: rae, general: general}
  end

  defp count, do: Repo.aggregate(Reaction, :count)

  test "the palette is six fixed keys" do
    assert Techat.Chat.Reactions.keys() ==
             ~w(check thumbs_up eyes heart celebrate question)

    assert length(Chat.reaction_palette()) == 6
  end

  test "a toggle adds, a second removes, and each member counts once",
       %{sam: sam, rae: rae, general: general} do
    message = message_fixture(sam, general, "Shipped")

    assert {:ok, :added, reloaded} = Chat.toggle_reaction(scope(rae), message.id, "check")
    assert [%Reaction{reaction: "check", member_id: rae_id}] = reloaded.reactions
    assert rae_id == rae.id

    assert {:ok, :added, _} = Chat.toggle_reaction(scope(sam), message.id, "check")
    assert {:ok, :added, _} = Chat.toggle_reaction(scope(rae), message.id, "heart")
    assert count() == 3

    {:ok, shown} = Chat.get_message(scope(sam), message.id)

    assert [
             %{key: "check", count: 2, mine?: true},
             %{key: "heart", count: 1, mine?: false}
           ] = Chat.reaction_summary(shown, sam.id)

    assert {:ok, :removed, reloaded} = Chat.toggle_reaction(scope(rae), message.id, "check")

    assert Enum.map(reloaded.reactions, &{&1.member_id, &1.reaction}) ==
             [{sam.id, "check"}, {rae.id, "heart"}]

    assert count() == 2
  end

  test "the unique index keeps one row per member, message and key",
       %{sam: sam, general: general} do
    message = message_fixture(sam, general)
    attrs = %{message_id: message.id, member_id: sam.id, reaction: "eyes"}
    Repo.insert!(struct(Reaction, attrs))

    assert_raise Ecto.ConstraintError, fn -> Repo.insert!(struct(Reaction, attrs)) end
  end

  test "an unknown key is refused", %{sam: sam, general: general} do
    message = message_fixture(sam, general)

    for key <- ["party_parrot", "", "CHECK", "check "] do
      assert {:error, :unknown_reaction} = Chat.toggle_reaction(scope(sam), message.id, key)
    end

    assert {:error, :unknown_reaction} = Chat.toggle_reaction(scope(sam), message.id, nil)
    assert count() == 0
  end

  test "a removed message takes no reaction, and removing one drops its reactions",
       %{sam: sam, rae: rae, general: general} do
    message = message_fixture(sam, general)
    {:ok, :added, _} = Chat.toggle_reaction(scope(rae), message.id, "thumbs_up")

    {:ok, removed} = Chat.delete_message(scope(sam), message.id)
    assert removed.reactions == []
    assert count() == 0

    assert {:error, :not_found} = Chat.toggle_reaction(scope(rae), message.id, "thumbs_up")
    assert count() == 0
  end

  test "nobody reacts in a private room or direct message they are not in",
       %{sam: sam, rae: rae, owner: owner} do
    private = room_fixture(sam, kind: "private", name: "Secret")
    secret = message_fixture(sam, private)

    assert {:error, :not_found} = Chat.toggle_reaction(scope(rae), secret.id, "eyes")
    assert {:error, :not_found} = Chat.toggle_reaction(scope(owner), secret.id, "eyes")

    {:ok, direct} = Chat.start_direct(scope(sam), [rae.id])
    dm = message_fixture(sam, direct, "Just us")

    assert {:error, :not_found} = Chat.toggle_reaction(scope(owner), dm.id, "heart")
    assert {:ok, :added, _} = Chat.toggle_reaction(scope(rae), dm.id, "heart")
    assert count() == 1
  end

  test "an open room needs joining and an archived one refuses",
       %{sam: sam, rae: rae} do
    room = room_fixture(sam, name: "Ops")
    message = message_fixture(sam, room)

    assert {:error, :not_joined} = Chat.toggle_reaction(scope(rae), message.id, "check")

    {:ok, _} = Chat.join_room(scope(rae), room.id)
    {:ok, _} = Chat.archive_room(scope(sam), room.id)
    assert {:error, :archived} = Chat.toggle_reaction(scope(rae), message.id, "check")
    assert count() == 0
  end

  test "a missing or malformed message id is not found", %{sam: sam} do
    assert {:error, :not_found} = Chat.toggle_reaction(scope(sam), 999_999, "check")
    assert {:error, _} = Chat.toggle_reaction(scope(sam), "nope", "check")
  end

  test "an agent reacts only in rooms it was added to", %{sam: sam, general: general} do
    {agent, _token} = agent_fixture(sam, %{"name" => "Claude"})
    message = message_fixture(sam, general)

    assert {:error, :not_found} = Chat.toggle_reaction(scope(agent), message.id, "eyes")

    {:ok, _} = Techat.Accounts.Agents.add_to_room(scope(sam), agent.id, general.id)
    assert {:ok, :added, _} = Chat.toggle_reaction(scope(agent), message.id, "eyes")
  end

  test "reactions are rate limited per member", %{sam: sam, general: general} do
    message = message_fixture(sam, general)

    results = for _ <- 1..31, do: Chat.toggle_reaction(scope(sam), message.id, "eyes")
    assert {:error, :too_fast} = List.last(results)
    assert Enum.count(results, &match?({:ok, _, _}, &1)) == 30
  end

  test "each change is broadcast on the room's topic", %{sam: sam, rae: rae, general: general} do
    message = message_fixture(sam, general)
    Events.subscribe(Events.room_topic(general.id))

    {:ok, :added, _} = Chat.toggle_reaction(scope(rae), message.id, "celebrate")
    assert_receive {:reactions_changed, %{id: id, reactions: [%{reaction: "celebrate"}]}}
    assert id == message.id

    {:ok, :removed, _} = Chat.toggle_reaction(scope(rae), message.id, "celebrate")
    assert_receive {:reactions_changed, %{id: ^id, reactions: []}}
  end
end
