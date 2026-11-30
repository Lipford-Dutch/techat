defmodule Techat.Repo.Migrations.AddAgentsAndQuestions do
  use Ecto.Migration

  def change do
    # An agent belongs to the person who added it. A person has no owner.
    # Agent tokens live in members_tokens (context "agent"), stored as a
    # SHA-256 hash, like reset links.
    alter table(:members) do
      add :owner_id, references(:members, on_delete: :nilify_all)
    end

    create index(:members, [:owner_id])

    # What an agent says it is working on, beside its name. Never set on a
    # person's message.
    alter table(:messages) do
      add :work_label, :string
    end

    # A question an agent asked a person in a room: the message that asks it,
    # who is asked, and once answered the reply that answered it.
    create table(:questions) do
      add :message_id, references(:messages, on_delete: :delete_all), null: false
      add :room_id, references(:rooms, on_delete: :delete_all), null: false
      add :agent_id, references(:members, on_delete: :delete_all), null: false
      add :asked_id, references(:members, on_delete: :delete_all), null: false
      add :answer_id, references(:messages, on_delete: :nilify_all)

      add :status, :string,
        null: false,
        default: "waiting",
        check: %{name: "questions_status", expr: "status IN ('waiting', 'answered', 'withdrawn')"}

      add :closed_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:questions, [:message_id])
    create index(:questions, [:asked_id, :status, :id])
    create index(:questions, [:agent_id, :id])

    # A retry with the same Idempotency-Key returns the first result. The key
    # is kept as a hash, so its length never matters; one row per agent and key.
    create table(:idempotency_keys) do
      add :agent_id, references(:members, on_delete: :delete_all), null: false
      add :key_hash, :binary, null: false
      add :kind, :string, null: false
      add :result_id, :integer

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:idempotency_keys, [:agent_id, :key_hash])
    create index(:idempotency_keys, [:inserted_at])
  end
end
