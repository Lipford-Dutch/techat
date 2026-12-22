defmodule Techat.Repo.Migrations.AddThumbnailsToUploads do
  use Ecto.Migration

  # An image attachment's thumbnail (#102): its stored name in the uploads
  # folder, its size, and whether one was made. `thumbnail_status` is nil
  # for a file stored before thumbnails existed (the backfill makes theirs),
  # "pending" while one is queued, "made", or "none" with the reason in
  # `thumbnail_reason`. Additive: older rows keep working unchanged.
  def change do
    alter table(:uploads) do
      add :thumbnail_name, :string
      add :thumbnail_width, :integer
      add :thumbnail_height, :integer
      add :thumbnail_status, :string
      add :thumbnail_reason, :string
      add :animated, :boolean
    end

    create index(:uploads, [:thumbnail_name])
  end
end
