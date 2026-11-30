defmodule Techat.Chat.RemovalTest do
  # Writes for real, outside the SQL sandbox, so it can look at the files.
  use ExUnit.Case, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias Techat.{Chat, Repo}
  alias Techat.Accounts.{Member, Scope}

  defp files do
    db = Techat.Data.database_path!()
    for path <- [db, db <> "-wal"], File.exists?(path), into: %{}, do: {path, File.read!(path)}
  end

  test "a removed message's text is in neither the database nor its log after a checkpoint" do
    marker = "removal-marker-#{System.unique_integer([:positive])}-zebra"

    Sandbox.unboxed_run(Repo, fn ->
      member = Techat.AccountsFixtures.member_fixture()
      scope = Scope.for_member(member)
      {:ok, room} = Chat.create_room(scope, %{"name" => "Removal #{marker}", "kind" => "open"})

      try do
        {:ok, message} = Chat.create_message(scope, room, %{"body" => "secret #{marker}"})
        {:ok, _} = Chat.update_message(scope, message.id, %{"body" => "edited #{marker}"})
        Techat.Checkpointer.checkpoint()
        # The test can see text in the files: the edited text is there now.
        assert Enum.any?(files(), fn {_, bytes} -> bytes =~ "edited #{marker}" end)

        {:ok, _} = Chat.delete_message(scope, message.id)
        assert [0, _, _] = Techat.Checkpointer.checkpoint()

        for {path, bytes} <- files() do
          refute bytes =~ "secret #{marker}", "the first text is still in #{path}"
          refute bytes =~ "edited #{marker}", "the edited text is still in #{path}"
        end
      after
        Repo.delete_all(Techat.Chat.Message)
        Repo.delete!(room)
        Repo.delete!(Repo.get!(Member, member.id))
      end
    end)
  end
end
