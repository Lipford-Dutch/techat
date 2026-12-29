defmodule Techat.Search.MigrationTest do
  # Runs the search migration for real, outside the SQL sandbox, on the test
  # database, so it can show how messages that existed before it are indexed.
  use ExUnit.Case, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias Techat.{Chat, Repo, Search}
  alias Techat.Accounts.Scope

  @version 20_261_130_113_622
  @path Application.app_dir(:techat, "priv/repo/migrations")

  # Loading a migration file again makes the compiler warn that the module is
  # redefined; that is expected here.
  defp migrate(direction, opts) do
    ExUnit.CaptureIO.capture_io(:stderr, fn ->
      Ecto.Migrator.run(Repo, @path, direction, Keyword.merge([log: false], opts))
    end)
  end

  test "a message that exists before the migration is found by its words, not its link address" do
    Sandbox.unboxed_run(Repo, fn ->
      member = Techat.AccountsFixtures.member_fixture()
      scope = Scope.for_member(member)
      {:ok, room} = Chat.create_room(scope, %{"name" => "Migration check", "kind" => "open"})

      try do
        # The index goes away, as on an install from before search.
        migrate(:down, to: @version)

        assert %{rows: []} =
                 Repo.query!("SELECT name FROM sqlite_master WHERE name = 'messages_fts'")

        now = DateTime.utc_now()

        Repo.insert_all(Techat.Chat.Message, [
          msg(
            member,
            room,
            "see [the roadmap](https://hidden-host.example.org/docs) and **bold**",
            now
          ),
          msg(member, room, "```\nIO.puts(:gizmo)\n```", now),
          Map.put(
            msg(member, room, "removed text", now),
            :deleted_at,
            DateTime.truncate(now, :second)
          )
        ])

        # Many messages, to cross a batch.
        Repo.insert_all(
          Techat.Chat.Message,
          for(n <- 1..600, do: msg(member, room, "filler number#{n}", now))
        )

        migrate(:up, all: true)

        assert found(scope, "roadmap") == 1
        assert found(scope, "bold") == 1
        assert found(scope, "gizmo") == 1
        assert found(scope, "hidden") == 0
        assert found(scope, "docs") == 0
        assert found(scope, "removed") == 0
        assert found(scope, "number600") == 1
        assert found(scope, "filler") == 20

        # Nothing was left to rebuild: the same answer after one.
        assert {:ok, 602} = Search.rebuild()
        assert found(scope, "roadmap") == 1
        assert found(scope, "hidden") == 0
      after
        migrate(:up, all: true)
        Repo.delete_all(Techat.Chat.Message)
        Repo.delete!(room)
        Repo.delete!(Repo.get!(Techat.Accounts.Member, member.id))
        Repo.query!("DELETE FROM messages_fts")
      end
    end)
  end

  defp found(scope, text) do
    {:ok, %{results: results}} = Search.search(scope, text)
    length(results)
  end

  defp msg(member, room, body, now) do
    %{
      room_id: room.id,
      author_id: member.id,
      body: body,
      body_html: elem(Techat.Chat.Markdown.render(body, []), 0),
      deleted_at: nil,
      inserted_at: now,
      updated_at: now
    }
  end
end
