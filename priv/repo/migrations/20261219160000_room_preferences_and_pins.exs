defmodule Techat.Repo.Migrations.RoomPreferencesAndPins do
  use Ecto.Migration

  def change do
    execute """
            ALTER TABLE memberships ADD COLUMN notification_level TEXT NOT NULL DEFAULT 'all'
              CHECK (notification_level IN ('all', 'mentions', 'muted'))
            """,
            "ALTER TABLE memberships DROP COLUMN notification_level"

    alter table(:messages) do
      add :pinned_at, :utc_datetime_usec
      add :pinned_by_id, references(:members, on_delete: :nilify_all)
    end

    create index(:messages, [:room_id, :pinned_at], where: "pinned_at IS NOT NULL")
  end
end
