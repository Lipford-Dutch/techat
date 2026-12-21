defmodule Techat.Repo.Migrations.AllowGuestRole do
  use Ecto.Migration

  # Lets a person's role be `guest`. `members.role` carries
  # `CHECK (role IN ('owner', 'member'))`, and SQLite cannot change a
  # column's CHECK in place, so the column is swapped for one with the wider
  # CHECK, as `AddEverythingNotificationLevel` does for a membership's
  # level: added, filled from the old one, the old one dropped and the new
  # one given its name, with ordinary statements in the migration's
  # transaction. Every row keeps its role. No index, trigger or view names
  # the column (checked first, so an unexpected schema stops the migration
  # before it changes anything).
  #
  # Going back must never widen what someone can read: the narrower column
  # has no guest, and a guest stored as a member would read every open
  # room. So, before the column narrows, every guest is deactivated as a
  # deactivation from Members does it (their sessions, password reset links
  # and push devices are deleted, so no browser stays signed in), and every
  # pending guest invite is deleted, so no link makes a member of someone
  # invited as a guest. Only then do the guests' rows become `member`: a
  # deactivated member who cannot sign in, whom an owner may reactivate.
  def up do
    swap(~w(owner member guest), "role")
  end

  def down do
    flush()
    now = "strftime('%Y-%m-%dT%H:%M:%SZ', 'now')"
    guests = "SELECT id FROM members WHERE role = 'guest'"

    execute """
    UPDATE members SET deactivated_at = #{now}, updated_at = #{now}
    WHERE role = 'guest' AND deactivated_at IS NULL
    """

    execute """
    DELETE FROM members_tokens
    WHERE context IN ('session', 'reset_password') AND member_id IN (#{guests})
    """

    execute "DELETE FROM push_subscriptions WHERE member_id IN (#{guests})"
    execute "DELETE FROM invites WHERE role = 'guest' AND used_at IS NULL"
    swap(~w(owner member), "CASE role WHEN 'guest' THEN 'member' ELSE role END")
  end

  defp swap(roles, value) do
    flush()
    refuse_dependents!()
    allowed = Enum.map_join(roles, ", ", &"'#{&1}'")

    execute """
    ALTER TABLE members ADD COLUMN role_next TEXT NOT NULL DEFAULT 'member'
      CHECK (role_next IN (#{allowed}))
    """

    execute "UPDATE members SET role_next = #{value}"
    execute "ALTER TABLE members DROP COLUMN role"
    execute "ALTER TABLE members RENAME COLUMN role_next TO role"
  end

  # An index, trigger or view on `members` that names `role` would make
  # `DROP COLUMN` fail or leave it pointing at nothing: stop instead.
  defp refuse_dependents! do
    %{rows: rows} =
      repo().query!("""
      SELECT type, name FROM sqlite_master
      WHERE type IN ('index', 'trigger', 'view') AND sql LIKE '%role%'
        AND (tbl_name = 'members' OR sql LIKE '%members%')
      """)

    if rows != [], do: raise("Something depends on members.role: #{inspect(rows)}")
  end
end
