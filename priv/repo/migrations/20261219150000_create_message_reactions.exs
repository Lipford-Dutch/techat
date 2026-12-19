defmodule Techat.Repo.Migrations.CreateMessageReactions do
  use Ecto.Migration

  def change do
    # One row per member, message and reaction key from the small palette in
    # `Techat.Chat.Reactions`. Gone with the message or the member.
    create table(:message_reactions) do
      add :message_id, references(:messages, on_delete: :delete_all), null: false
      add :member_id, references(:members, on_delete: :delete_all), null: false
      add :reaction, :string, null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:message_reactions, [:message_id, :member_id, :reaction])
    create index(:message_reactions, [:member_id])
  end
end
