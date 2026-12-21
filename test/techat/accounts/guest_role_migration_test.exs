defmodule Techat.Accounts.GuestRoleMigrationTest do
  # Runs the guest role migration down and up for real, outside the SQL
  # sandbox, on a database that has people in it.
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias Techat.Repo
  alias Techat.Accounts.Member

  @version 20_261_222_090_100
  @path Application.app_dir(:techat, "priv/repo/migrations")

  defp migrate(direction, opts) do
    ExUnit.CaptureIO.capture_io(:stderr, fn ->
      Ecto.Migrator.run(Repo, @path, direction, Keyword.merge([log: false], opts))
    end)
  end

  defp role_constraint do
    %{rows: [[sql]]} =
      Repo.query!("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'members'")

    sql
  end

  test "down makes guests members and refuses the role; up allows it again, rows kept" do
    Sandbox.unboxed_run(Repo, fn ->
      member = Techat.AccountsFixtures.member_fixture(%{"name" => "Kept Member"})
      guest = Techat.AccountsFixtures.guest_fixture([], %{"name" => "Kept Guest"})

      try do
        migrate(:down, to: @version)

        refute role_constraint() =~ "'guest'"
        assert Repo.get!(Member, guest.id).role == "member"
        assert Repo.get!(Member, member.id).name == "Kept Member"

        assert_raise Exqlite.Error, ~r/CHECK constraint failed/, fn ->
          Repo.query!("UPDATE members SET role = 'guest' WHERE id = ?", [guest.id])
        end

        migrate(:up, all: true)

        assert role_constraint() =~ "role IN ('owner', 'member', 'guest')"
        Repo.query!("UPDATE members SET role = 'guest' WHERE id = ?", [guest.id])
        assert Repo.get!(Member, guest.id).role == "guest"
        assert %{rows: [["ok"]]} = Repo.query!("PRAGMA integrity_check")
      after
        migrate(:up, all: true)
        ids = [guest.id, member.id]
        Repo.delete_all(from(m in Techat.Chat.Membership, where: m.member_id in ^ids))
        Repo.delete!(Repo.get!(Member, guest.id))
        Repo.delete!(Repo.get!(Member, member.id))
      end
    end)
  end
end
