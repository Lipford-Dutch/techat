defmodule Techat.Repo.Migrations.AddUnreadMentionsAndDirect do
  use Ecto.Migration

  def change do
    # The last message the member has read in the room; nil means none.
    alter table(:memberships) do
      add :last_read_message_id, :integer
    end

    # Existing installs start with everything read, not with all history unread.
    execute(
      """
      UPDATE memberships SET last_read_message_id =
        (SELECT max(id) FROM messages WHERE messages.room_id = memberships.room_id)
      """,
      ""
    )

    # A direct message's member ids, sorted and joined ("3,8,12"). The unique
    # index keeps one conversation per set of people, also when two people
    # start it at the same moment. Null for every other room.
    alter table(:rooms) do
      add :direct_key, :string
    end

    create unique_index(:rooms, [:direct_key])

    # Who a message mentions, by member id: written when the message is saved
    # or edited, so a rename never breaks a mention and text alone mentions nobody.
    create table(:mentions) do
      add :message_id, references(:messages, on_delete: :delete_all), null: false
      add :member_id, references(:members, on_delete: :delete_all), null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:mentions, [:message_id, :member_id])
    create index(:mentions, [:member_id, :message_id])
  end
end
