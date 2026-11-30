defmodule Techat.Repo.Migrations.AddPushSubscriptions do
  use Ecto.Migration

  def change do
    # One browser on one device that may be sent notifications: the push
    # service's address and the browser's keys. A run of failed sends is
    # counted from `failing_since`; a week of them removes the row.
    create table(:push_subscriptions) do
      add :member_id, references(:members, on_delete: :delete_all), null: false
      add :endpoint, :text, null: false
      add :p256dh, :binary, null: false
      add :auth, :binary, null: false
      add :name, :string, null: false
      add :last_used_at, :utc_datetime
      add :failing_since, :utc_datetime
      add :failures, :integer, null: false, default: 0

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:push_subscriptions, [:endpoint])
    create index(:push_subscriptions, [:member_id])

    # Which notifications a person wants. No row means every kind is on and
    # message text is shown.
    create table(:push_settings) do
      add :member_id, references(:members, on_delete: :delete_all), null: false
      add :mentions, :boolean, null: false, default: true
      add :direct_messages, :boolean, null: false, default: true
      add :questions, :boolean, null: false, default: true
      add :work, :boolean, null: false, default: true
      add :show_text, :boolean, null: false, default: true
    end

    create unique_index(:push_settings, [:member_id])
  end
end
