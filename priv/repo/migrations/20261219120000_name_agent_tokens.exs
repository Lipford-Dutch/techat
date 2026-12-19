defmodule Techat.Repo.Migrations.NameAgentTokens do
  use Ecto.Migration

  def change do
    alter table(:members_tokens) do
      add :name, :string
    end

    execute "UPDATE members_tokens SET name = 'primary' WHERE context = 'agent'", "SELECT 1"

    create unique_index(:members_tokens, [:member_id, :name], where: "context = 'agent'")
  end
end
