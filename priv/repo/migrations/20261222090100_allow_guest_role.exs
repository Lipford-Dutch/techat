defmodule Techat.Repo.Migrations.AllowGuestRole do
  use Ecto.Migration

  # `members.role` carries `CHECK (role IN ('owner', 'member'))`, and SQLite
  # cannot alter a CHECK. Rebuilding `members` would mean rebuilding every
  # table that points at it, so this takes SQLite's documented way to loosen
  # a constraint every row already satisfies (sqlite.org/lang_altertable.html,
  # "the following simpler procedure"): rewrite the table's SQL in the
  # schema, raise the schema version so every connection reads it again,
  # and check integrity. Every existing role is still allowed, so no row is
  # touched. Down turns guests into members first, then puts the old
  # constraint back.
  @old "role IN ('owner', 'member')"
  @new "role IN ('owner', 'member', 'guest')"

  def up, do: rewrite(@old, @new)

  def down do
    execute("UPDATE members SET role = 'member' WHERE role = 'guest'")
    rewrite(@new, @old)
  end

  defp rewrite(from, to) do
    repo = repo()
    flush()

    %{rows: [[sql]]} =
      repo.query!("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'members'")

    unless String.contains?(sql, from),
      do: raise("members.role has an unexpected constraint: #{sql}")

    %{rows: [[version]]} = repo.query!("PRAGMA schema_version")
    repo.query!("PRAGMA writable_schema = ON")

    repo.query!(
      "UPDATE sqlite_master SET sql = ?1 WHERE type = 'table' AND name = 'members'",
      [String.replace(sql, from, to)]
    )

    repo.query!("PRAGMA schema_version = #{version + 1}")
    repo.query!("PRAGMA writable_schema = OFF")

    %{rows: [["ok"]]} = repo.query!("PRAGMA integrity_check")
  end
end
