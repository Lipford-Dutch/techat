defmodule Techat.Repo.Migrations.AddWebhookDeliveriesAndLinkTimestamps do
  use Ecto.Migration

  def up do
    create table(:webhook_deliveries) do
      add :webhook_id, references(:webhooks, on_delete: :delete_all), null: false
      add :event_id, :string, null: false
      add :event_type, :string, null: false
      add :status, :string, null: false
      add :http_status, :integer
      add :result_text, :string
      add :attempts, :integer, null: false, default: 0
      add :is_test, :boolean, null: false, default: false
      add :payload, :text
      add :attempted_at, :utc_datetime
      add :inserted_at, :utc_datetime, null: false
    end

    create index(:webhook_deliveries, [:webhook_id, :id])
    create index(:webhook_deliveries, [:status, :inserted_at])

    alter table(:link_received_events) do
      add :inserted_at, :utc_datetime
    end

    create index(:link_received_events, [:inserted_at])

    alter table(:link_activities) do
      add :inserted_at, :utc_datetime
    end

    create index(:link_activities, [:inserted_at])

    now = DateTime.utc_now(:second) |> DateTime.to_iso8601()

    execute("UPDATE link_received_events SET inserted_at = '#{now}' WHERE inserted_at IS NULL")

    execute("UPDATE link_activities SET inserted_at = '#{now}' WHERE inserted_at IS NULL")
  end

  def down do
    drop index(:link_activities, [:inserted_at])

    alter table(:link_activities) do
      remove :inserted_at
    end

    drop index(:link_received_events, [:inserted_at])

    alter table(:link_received_events) do
      remove :inserted_at
    end

    drop table(:webhook_deliveries)
  end
end
