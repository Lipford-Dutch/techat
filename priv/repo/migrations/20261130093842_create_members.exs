defmodule Techat.Repo.Migrations.CreateMembers do
  use Ecto.Migration

  def change do
    create table(:members) do
      add :name, :string, null: false
      add :email, :string, collate: :nocase

      add :kind, :string,
        null: false,
        default: "person",
        check: %{name: "members_kind", expr: "kind IN ('person', 'agent')"}

      add :role, :string,
        null: false,
        default: "member",
        check: %{name: "members_role", expr: "role IN ('owner', 'member')"}

      # A person always signs in with an email and a password; agents (M6) hold tokens.
      add :hashed_password, :string,
        check: %{
          name: "members_person_signs_in",
          expr: "kind != 'person' OR (hashed_password IS NOT NULL AND email IS NOT NULL)"
        }

      add :deactivated_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:members, [:email])

    create table(:members_tokens) do
      add :member_id, references(:members, on_delete: :delete_all), null: false
      add :token, :binary, null: false, size: 32
      add :context, :string, null: false
      add :used_at, :utc_datetime

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:members_tokens, [:member_id])
    create unique_index(:members_tokens, [:context, :token])

    create table(:invites) do
      add :token_hash, :binary, null: false
      add :created_by_id, references(:members, on_delete: :nilify_all)
      add :member_id, references(:members, on_delete: :nilify_all)
      add :expires_at, :utc_datetime, null: false
      add :used_at, :utc_datetime
      add :revoked_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:invites, [:token_hash])
    create unique_index(:invites, [:member_id])
  end
end
