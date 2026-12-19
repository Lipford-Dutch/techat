defmodule Techat.Repo.Migrations.LinkV1 do
  use Ecto.Migration

  def change do
    create table(:link_connections) do
      add :key, :string
      add :instance_id, :string
      add :peer, :map
      add :granted, :map
      add :digest, :binary
      add :encrypted, :binary
      add :private, :boolean
      add :status, :string
      add :reason, :string
      add :paused_at, :string
      add :created_at, :string
      add :updated_at, :string
      add :retry_until, :integer
      add :retry_at, :integer
      add :cursor, :string
    end

    create unique_index(:link_connections, [:key])
    create unique_index(:link_connections, [:digest])

    create table(:link_pairing_codes) do
      add :digest, :binary
      add :expires, :integer
      add :attempts, :integer
      add :private, :boolean
      add :scopes, :map
    end

    create unique_index(:link_pairing_codes, [:digest])

    create table(:link_external_links) do
      add :connection_id, references(:link_connections, on_delete: :delete_all)
      add :room_id, references(:rooms, on_delete: :delete_all)
      add :project_id, :string
      add :url, :string
      add :preview, :map
      add :fetched, :integer
      add :archived, :boolean
    end

    create unique_index(:link_external_links, [:connection_id, :room_id, :project_id])

    create table(:link_outbox_events) do
      add :connection_id, references(:link_connections, on_delete: :delete_all)
      add :event_id, :string
      add :event, :map
      add :attempts, :integer
      add :due, :integer
      add :error, :string
    end

    create unique_index(:link_outbox_events, [:event_id])

    create table(:link_received_events) do
      add :connection_id, references(:link_connections, on_delete: :delete_all)
      add :event_id, :string
    end

    create unique_index(:link_received_events, [:connection_id, :event_id])

    create table(:link_activities) do
      add :room_id, references(:rooms, on_delete: :delete_all)
      add :event_id, :string
      add :entry, :map
    end

    create unique_index(:link_activities, [:event_id, :room_id])
    create unique_index(:link_connections, [:instance_id], where: "status != 'revoked'")
    create index(:link_outbox_events, [:connection_id, :due])
    create index(:link_activities, [:room_id, :id])
  end
end
