defmodule Techat.Repo.Migrations.AddWorkRequestsAndConnectors do
  use Ecto.Migration

  def change do
    # A person's connector: a program on their own machine that starts their
    # agents. Its token is stored only as a SHA-256 digest.
    create table(:connectors) do
      add :member_id, references(:members, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :token_hash, :binary, null: false
      add :last_seen_at, :utc_datetime

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:connectors, [:token_hash])
    create index(:connectors, [:member_id])

    # The other members an agent's owner allows to ask it to start work.
    create table(:agent_starters) do
      add :agent_id, references(:members, on_delete: :delete_all), null: false
      add :member_id, references(:members, on_delete: :delete_all), null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:agent_starters, [:agent_id, :member_id])
    create index(:agent_starters, [:member_id])

    # A request for an agent to start work on a message. `text` and `title`
    # are fixed when asked. A claim is stored as its SHA-256 digest.
    create table(:work_requests) do
      add :agent_id, references(:members, on_delete: :delete_all), null: false
      add :requester_id, references(:members, on_delete: :delete_all), null: false
      add :room_id, references(:rooms, on_delete: :delete_all), null: false
      add :message_id, references(:messages, on_delete: :delete_all), null: false
      add :thread_id, references(:messages, on_delete: :delete_all), null: false
      add :title, :string, null: false
      add :text, :text, null: false

      add :status, :string,
        null: false,
        default: "queued",
        check: %{
          name: "work_requests_status",
          expr: "status IN ('queued', 'started', 'finished', 'failed', 'cancelled')"
        }

      add :claim_hash, :binary
      add :hand_outs, :integer, null: false, default: 0
      add :handed_out_at, :utc_datetime
      add :started_at, :utc_datetime
      add :ended_at, :utc_datetime
      add :exit_status, :integer
      add :reason, :string

      timestamps(type: :utc_datetime)
    end

    # One open request per agent and message: asking twice at once queues one.
    create unique_index(:work_requests, [:agent_id, :message_id],
             where: "status IN ('queued', 'started')",
             name: :work_requests_one_open
           )

    create index(:work_requests, [:status, :agent_id, :id])
    create index(:work_requests, [:requester_id, :id])
    create index(:work_requests, [:message_id])
  end
end
