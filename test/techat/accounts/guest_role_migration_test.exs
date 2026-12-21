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

  defp count(sql, params) do
    %{rows: [[n]]} = Repo.query!(sql, params)
    n
  end

  defp invite_exists?(id),
    do: count("SELECT count(*) FROM invites WHERE id = ?", [id]) == 1

  defp sessions(id),
    do: count("SELECT count(*) FROM members_tokens WHERE member_id = ?", [id])

  defp devices(id), do: count("SELECT count(*) FROM push_subscriptions WHERE member_id = ?", [id])

  defp invite!(owner, role, used_at) do
    now = DateTime.utc_now(:second)

    Repo.insert!(%Techat.Accounts.Invite{
      token_hash: :crypto.strong_rand_bytes(32),
      created_by_id: owner.id,
      role: role,
      room_ids: if(role == "guest", do: [], else: nil),
      expires_at: DateTime.add(now, 1, :day),
      used_at: used_at
    })
  end

  defp device!(member) do
    Repo.query!(
      "INSERT INTO push_subscriptions (member_id, endpoint, p256dh, auth, name, inserted_at) VALUES (?, ?, x'01', x'02', 'Phone', '2026-12-21T10:00:00Z')",
      [member.id, "https://push.example/#{member.id}"]
    )
  end

  defp exec(conn, sql) do
    case Sqlite3.execute(conn, sql) do
      :ok -> :ok
      {:error, message} -> {:error, message}
    end
  end

  test "down deactivates guests, ends their sessions and drops pending guest invites; up allows guest again" do
    Sandbox.unboxed_run(Repo, fn ->
      owner = Techat.AccountsFixtures.owner_fixture(%{"name" => "Kept Owner"})
      member = Techat.AccountsFixtures.member_fixture(%{"name" => "Kept Member"})
      guest = Techat.AccountsFixtures.guest_fixture([], %{"name" => "Kept Guest"})
      {agent, _} = Techat.AccountsFixtures.agent_fixture(member)
      ids = [owner.id, member.id, guest.id, agent.id]
      Techat.Accounts.generate_session_token(member)
      Techat.Accounts.generate_session_token(guest)
      device!(member)
      device!(guest)
      guest_invite = invite!(owner, "guest", nil)
      used_guest_invite = invite!(owner, "guest", DateTime.utc_now(:second))
      member_invite = invite!(owner, "member", nil)
      invite_ids = [guest_invite.id, used_guest_invite.id, member_invite.id]

      try do
        before_rows = rows()
        before_roles = roles()
        assert {guest.id, "guest"} in before_roles
        assert sessions(guest.id) == 1 and devices(guest.id) == 1

        migrate(:down, to: @version)

        clean!()
        refute role_check() =~ "'guest'"

        # Everyone but the guest is untouched; the guest is deactivated.
        {[guest_row], others} = Enum.split_with(rows(), fn [id | _] -> id == guest.id end)
        assert others == Enum.reject(before_rows, fn [id | _] -> id == guest.id end)
        [_, "Kept Guest", _, "person", _, deactivated_at | _] = guest_row
        assert is_binary(deactivated_at)
        # Fields only, not the schema: later migrations add columns the
        # schema reads.
        assert Repo.one!(from(m in Member, where: m.id == ^guest.id, select: m.deactivated_at))

        # No browser of the guest's stays signed in; the member's does.
        assert sessions(guest.id) == 0 and devices(guest.id) == 0
        assert sessions(member.id) == 1 and devices(member.id) == 1

        # A pending guest invite is gone, so no link makes them a member.
        refute invite_exists?(guest_invite.id)
        assert invite_exists?(used_guest_invite.id)
        assert invite_exists?(member_invite.id)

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
          down_rows = rows()
          down_roles = roles()
          migrate(:up, all: true)

          clean!()
          assert rows() == down_rows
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
        Repo.delete_all(from(i in Techat.Accounts.Invite, where: i.id in ^invite_ids))

        Repo.query!("DELETE FROM push_subscriptions WHERE member_id IN (?, ?)", [
          member.id,
          guest.id
        ])

        Repo.delete_all(from(m in Techat.Chat.Membership, where: m.member_id in ^ids))
        Repo.delete_all(from(t in Techat.Accounts.MemberToken, where: t.member_id in ^ids))
        Repo.delete_all(from(m in Member, where: m.id == ^agent.id))
        Repo.delete_all(from(m in Member, where: m.id in ^ids))
      end
    end)
  end
end
