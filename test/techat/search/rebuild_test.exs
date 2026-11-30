defmodule Techat.Search.RebuildTest do
  use Techat.DataCase

  alias Techat.{Chat, Search}
  alias Techat.Accounts.Scope

  defp scope(member), do: Scope.for_member(member)

  defp table_sql,
    do: Repo.query!("SELECT sql FROM sqlite_master WHERE name = 'messages_fts'").rows

  defp answers(scope, queries) do
    for q <- queries do
      {:ok, %{results: results}} = Search.search(scope, q)
      {q, Enum.map(results, & &1.id)}
    end
  end

  test "dropping and rebuilding gives the same results as the live index" do
    sam = member_fixture()
    rae = member_fixture()
    room = room_fixture(sam, %{name: "Plans"})
    private = room_fixture(sam, %{name: "Hidden", kind: "private"})

    message_fixture(sam, room, "Café **budget** for [the roadmap](https://x.example.org/a)")
    edited = message_fixture(sam, room, "first wording")
    {:ok, _} = Chat.update_message(scope(sam), edited.id, %{"body" => "second wording"})
    removed = message_fixture(sam, room, "doomed words")
    {:ok, _} = Chat.delete_message(scope(sam), removed.id)
    message_fixture(sam, private, "private budget")
    message_fixture(sam, room, "```\ncode budget\n```")

    queries = [
      "budget",
      "cafe",
      "roadmap",
      "x.example",
      "first",
      "second wording",
      "doomed",
      "code"
    ]

    live = for who <- [sam, rae], do: answers(scope(who), queries)
    sql = table_sql()

    assert {:ok, 4} = Search.rebuild()

    assert for(who <- [sam, rae], do: answers(scope(who), queries)) == live
    assert table_sql() == sql
    assert [{"budget", [_, _, _]} | _] = hd(live)
  end

  test "rebuilding an empty index, and in more than one batch" do
    assert {:ok, 0} = Search.rebuild()

    sam = member_fixture()
    room = room_fixture(sam)
    many_messages(sam, room, 1_203)

    assert {:ok, 1_203} = Search.rebuild()
    assert {:ok, %{results: results}} = Search.search(scope(sam), "number 1203")
    assert length(results) == 1
  end

  test "the migration and the rebuild make the same table" do
    [[from_migration]] = table_sql()
    {:ok, _} = Search.rebuild()
    assert table_sql() == [[from_migration]]
    assert from_migration =~ "unicode61 remove_diacritics 2"
  end
end
