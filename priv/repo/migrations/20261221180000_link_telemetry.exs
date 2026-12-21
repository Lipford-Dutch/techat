defmodule Techat.Repo.Migrations.LinkTelemetry do
  use Ecto.Migration

  def change do
    alter table(:link_connections) do
      add :last_push_at, :string
      add :last_pull_at, :string
      add :skipped_events, :integer, default: 0, null: false
    end

    alter table(:link_outbox_events) do
      add :attempted_at, :string
    end
  end
end
