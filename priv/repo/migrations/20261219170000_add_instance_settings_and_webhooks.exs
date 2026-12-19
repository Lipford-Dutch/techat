defmodule Techat.Repo.Migrations.AddInstanceSettingsAndWebhooks do
  use Ecto.Migration

  def up do
    # Install-wide settings, one row per key: the durable instance id, and
    # whether outbound deliveries are paused (set by a restore).
    create table(:instance_settings, primary_key: false) do
      add :key, :string, primary_key: true
      add :value, :string, null: false
      add :updated_at, :utc_datetime, null: false
    end

    now = DateTime.utc_now(:second) |> DateTime.to_iso8601()
    id = "inst_" <> Techat.Base58Token.random(24)

    execute(
      "INSERT INTO instance_settings (key, value, updated_at) VALUES ('instance_id', '#{id}', '#{now}')"
    )

    # Owner-managed outbound webhooks (Standard Webhooks 1.0).
    create table(:webhooks) do
      add :name, :string, null: false
      add :url, :string, null: false
      add :secret, :string, null: false
      add :events, :string, null: false
      add :room_id, references(:rooms, on_delete: :delete_all)
      add :allow_private, :boolean, null: false, default: false
      add :created_by_id, references(:members, on_delete: :nilify_all)
      add :last_status, :integer
      add :last_error, :string
      add :last_attempt_at, :utc_datetime
      add :last_success_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create index(:webhooks, [:room_id])

    # Inbound room alerts: one signed endpoint per room and source, posting
    # as an agent member of the room made for it.
    create table(:room_alert_hooks) do
      add :name, :string, null: false
      add :room_id, references(:rooms, on_delete: :delete_all), null: false
      add :agent_id, references(:members, on_delete: :delete_all), null: false
      add :token_hash, :binary, null: false
      add :secret, :string, null: false
      add :created_by_id, references(:members, on_delete: :nilify_all)
      add :last_used_at, :utc_datetime

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:room_alert_hooks, [:token_hash])
    create index(:room_alert_hooks, [:room_id])

    # The webhook-id of each alert accepted, so a replayed one is ignored.
    create table(:room_alert_receipts) do
      add :hook_id, references(:room_alert_hooks, on_delete: :delete_all), null: false
      add :webhook_id, :string, null: false
      add :inserted_at, :utc_datetime, null: false
    end

    create unique_index(:room_alert_receipts, [:hook_id, :webhook_id])
    create index(:room_alert_receipts, [:inserted_at])
  end

  def down do
    drop table(:room_alert_receipts)
    drop table(:room_alert_hooks)
    drop table(:webhooks)
    drop table(:instance_settings)
  end
end
