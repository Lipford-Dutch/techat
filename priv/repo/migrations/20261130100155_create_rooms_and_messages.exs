defmodule Techat.Repo.Migrations.CreateRoomsAndMessages do
  use Ecto.Migration

  def change do
    create table(:rooms) do
      add :name, :string, null: false
      add :slug, :string, null: false

      # `direct` arrives in M3; the column already allows it.
      add :kind, :string,
        null: false,
        check: %{name: "rooms_kind", expr: "kind IN ('open', 'private', 'direct')"}

      add :created_by_id, references(:members, on_delete: :nilify_all)
      add :join_by_default, :boolean, null: false, default: false
      add :archived_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:rooms, [:slug])

    create table(:memberships) do
      add :room_id, references(:rooms, on_delete: :delete_all), null: false
      add :member_id, references(:members, on_delete: :delete_all), null: false
      add :last_viewed_at, :utc_datetime_usec

      timestamps(type: :utc_datetime)
    end

    create unique_index(:memberships, [:room_id, :member_id])
    create index(:memberships, [:member_id])

    create table(:messages) do
      add :room_id, references(:rooms, on_delete: :delete_all), null: false
      add :author_id, references(:members, on_delete: :restrict), null: false
      # Both are cleared when the message is removed.
      add :body, :text
      add :body_html, :text
      add :edited_at, :utc_datetime
      add :deleted_at, :utc_datetime

      timestamps(type: :utc_datetime_usec)
    end

    # History is paged by id within a room.
    create index(:messages, [:room_id, :id])

    # The first room, joined by everyone who arrives. Created here so every
    # install has it from its first run.
    execute(
      """
      INSERT INTO rooms (name, slug, kind, join_by_default, inserted_at, updated_at)
      VALUES ('general', 'general', 'open', 1, strftime('%Y-%m-%dT%H:%M:%SZ', 'now'), strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
      """,
      "DELETE FROM rooms WHERE slug = 'general'"
    )
  end
end
