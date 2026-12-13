defmodule Techat.Repo.Migrations.CreatePersonalTokens do
  use Ecto.Migration

  def change do
    # A person's personal access token (`tcp_`) for the HTTP API and MCP:
    # its name, what it may do (space-separated scopes) and when it was
    # last used. The token itself is stored only as a SHA-256 digest.
    create table(:personal_tokens) do
      add :member_id, references(:members, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :token_hash, :binary, null: false
      add :scopes, :string, null: false
      add :last_used_at, :utc_datetime

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:personal_tokens, [:token_hash])
    create index(:personal_tokens, [:member_id])
  end
end
