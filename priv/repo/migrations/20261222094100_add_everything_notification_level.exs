defmodule Techat.Repo.Migrations.AddEverythingNotificationLevel do
  use Ecto.Migration

  # Lets a membership's level be `everything` (Every message). SQLite cannot
  # change a column's CHECK in place, so the column is swapped for one with
  # the wider CHECK: added, filled from the old one, the old one dropped and
  # the new one given its name. Every row keeps its level. Going back turns
  # Every message into the default, `all`.
  def up do
    swap(~w(everything all mentions muted), "notification_level")
  end

  def down do
    swap(
      ~w(all mentions muted),
      "CASE notification_level WHEN 'everything' THEN 'all' ELSE notification_level END"
    )
  end

  defp swap(levels, value) do
    allowed = Enum.map_join(levels, ", ", &"'#{&1}'")

    execute """
    ALTER TABLE memberships ADD COLUMN notification_level_next TEXT NOT NULL DEFAULT 'all'
      CHECK (notification_level_next IN (#{allowed}))
    """

    execute "UPDATE memberships SET notification_level_next = #{value}"
    execute "ALTER TABLE memberships DROP COLUMN notification_level"

    execute "ALTER TABLE memberships RENAME COLUMN notification_level_next TO notification_level"
  end
end
