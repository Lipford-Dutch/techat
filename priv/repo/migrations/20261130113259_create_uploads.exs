defmodule Techat.Repo.Migrations.CreateUploads do
  use Ecto.Migration

  def change do
    create table(:uploads) do
      # Random, fanned into subfolders; no part of the original name.
      add :stored_name, :string, null: false
      # For display and download only, never a path.
      add :original_name, :string, null: false
      # Decided by the server from the file's first bytes.
      add :content_type, :string, null: false
      add :size, :integer, null: false
      add :width, :integer
      add :height, :integer

      add :kind, :string,
        null: false,
        check: %{name: "uploads_kind", expr: "kind IN ('attachment', 'photo')"}

      add :uploader_id, references(:members, on_delete: :restrict), null: false
      # Set for an attachment; nil for a photo.
      add :message_id, references(:messages, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create unique_index(:uploads, [:stored_name])
    create index(:uploads, [:message_id])

    alter table(:members) do
      add :photo_id, references(:uploads, on_delete: :nilify_all)
    end
  end
end
