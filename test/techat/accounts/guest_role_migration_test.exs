defmodule Techat.Accounts.GuestRoleMigrationTest do
  # Runs the guest role migration down and up for real, outside the SQL
  # sandbox, on a database that has people (and an agent) in it.
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias Exqlite.Sqlite3
  alias Techat.Repo
  alias Techat.Accounts.Member

  @version 20_261_222_100_100
  @path Application.app_dir(:techat, "priv/repo/migrations")

  defp migrate(direction, opts) do
    ExUnit.CaptureIO.capture_io(:stderr, fn ->
      Ecto.Migrator.run(Repo, @path, direction, Keyword.merge([log: false], opts))
    end)
  end

  # Every member row, every column but `role`, and the roles apart.
  defp rows do
    %{rows: rows} =
      Repo.query!(
        "SELECT id, name, email, kind, hashed_password, deactivated_at, photo_id, owner_id, inserted_at, updated_at FROM members ORDER BY id"
      )

    rows
  end

  defp roles do
    Repo.all(from(m in Member, order_by: m.id, select: {m.id, m.role}))
  end

  defp clean! do
    assert %{rows: [["ok"]]} = Repo.query!("PRAGMA integrity_check")
    assert %{rows: []} = Repo.query!("PRAGMA foreign_key_check")
  end

  defp role_check do
    %{rows: [[sql]]} =
      Repo.query!("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'members'")

    sql
  end

  defp exec(conn, sql) do
    case Sqlite3.execute(conn, sql) do
      :ok -> :ok
      {:error, message} -> {:error, message}
    end
  end

  test "down turns guests into members; up allows guest again, keeping every row" do
    Sandbox.unboxed_run(Repo, fn ->
      owner = Techat.AccountsFixtures.owner_fixture(%{"name" => "Kept Owner"})
      member = Techat.AccountsFixtures.member_fixture(%{"name" => "Kept Member"})
      guest = Techat.AccountsFixtures.guest_fixture([], %{"name" => "Kept Guest"})
      {agent, _} = Techat.AccountsFixtures.agent_fixture(member)
      ids = [owner.id, member.id, guest.id, agent.id]

      try do
        before_rows = rows()
        before_roles = roles()
        assert {guest.id, "guest"} in before_roles

        migrate(:down, to: @version)

        clean!()
        refute role_check() =~ "'guest'"
        assert rows() == before_rows

        assert roles() ==
                 Enum.map(before_roles, fn {id, r} ->
                   {id, if(r == "guest", do: "member", else: r)}
                 end)

        assert_raise Exqlite.Error, ~r/CHECK constraint failed/, fn ->
          Repo.query!("UPDATE members SET role = 'guest' WHERE id = ?", [guest.id])
        end

        # A connection opened before the migration, as a running server's pool is.
        {:ok, other} = Sqlite3.open(Repo.config()[:database])

        try do
          down_roles = roles()
          migrate(:up, all: true)

          clean!()
          assert rows() == before_rows
          assert roles() == down_roles

          assert :ok = exec(other, "UPDATE members SET role = 'guest' WHERE id = #{guest.id}")
          assert Repo.get!(Member, guest.id).role == "guest"

          # The column still refuses anything else, on both connections.
          assert {:error, message} =
                   exec(other, "UPDATE members SET role = 'admin' WHERE id = #{guest.id}")

          assert message =~ "CHECK constraint failed"

          assert_raise Exqlite.Error, ~r/CHECK constraint failed/, fn ->
            Repo.query!("UPDATE members SET role = 'viewer' WHERE id = ?", [member.id])
          end

          assert_raise Exqlite.Error, ~r/NOT NULL constraint failed/, fn ->
            Repo.query!("UPDATE members SET role = NULL WHERE id = ?", [member.id])
          end

          assert Repo.get!(Member, member.id).role == "member"
          clean!()
        after
          Sqlite3.close(other)
        end
      after
        migrate(:up, all: true)
        Repo.delete_all(from(m in Techat.Chat.Membership, where: m.member_id in ^ids))
        Repo.delete_all(from(t in Techat.Accounts.MemberToken, where: t.member_id in ^ids))
        Repo.delete_all(from(m in Member, where: m.id == ^agent.id))
        Repo.delete_all(from(m in Member, where: m.id in ^ids))
      end
    end)
  end
end
