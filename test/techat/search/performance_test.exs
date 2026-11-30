defmodule Techat.Search.PerformanceTest do
  use Techat.DataCase

  alias Techat.Search
  alias Techat.Accounts.Scope

  @moduletag timeout: 120_000

  # About three seconds to build, so not in the default run:
  # `mix test --include performance`.
  @tag :performance
  test "twenty thousand messages answer well under a second, through the index" do
    sam = member_fixture()
    rae = member_fixture()
    room = room_fixture(sam)
    many_messages(sam, room, 20_000)
    other = room_fixture(rae, %{kind: "private"})
    many_messages(rae, other, 2_000)
    {:ok, 22_000} = Search.rebuild()

    scope = Scope.for_member(sam)

    # A word in every message, a word in one, and a word in none.
    for text <- ["message", "number 17000", "absent"] do
      {micros, {:ok, %{results: results}}} = :timer.tc(fn -> Search.search(scope, text) end)

      assert micros < 500_000, "#{text} took #{div(micros, 1000)} ms"
      assert length(results) <= 20
    end

    {micros, {:ok, %{results: results}}} =
      :timer.tc(fn -> Search.search(scope, "message", room: room, author: sam, page: 400) end)

    assert micros < 500_000
    assert length(results) == 20
  end

  test "the plan reads the full-text index and the room rule is in the same query" do
    sam = member_fixture()
    scope = Scope.for_member(sam)

    query = Search.matches(scope, ~s("budget"), [], 1)
    {sql, params} = Ecto.Adapters.SQL.to_sql(:all, Repo, query)
    %{rows: rows} = Repo.query!("EXPLAIN QUERY PLAN " <> sql, params)
    plan = rows |> Enum.map_join("\n", &List.last/1)

    # The full-text table is read by its index, in message order, so there
    # is no sort of everything that matched.
    assert plan =~ "VIRTUAL TABLE INDEX", plan
    refute plan =~ "TEMP B-TREE", plan
    assert sql =~ ~s("messages_fts")
    assert sql =~ ~s("memberships")
  end
end
