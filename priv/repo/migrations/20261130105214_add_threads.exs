defmodule Techat.Repo.Migrations.AddThreads do
  use Ecto.Migration

  def change do
    alter table(:messages) do
      # A reply's thread parent: always a top-level message in the same room.
      add :parent_id, references(:messages, on_delete: :nothing)
      # A reply that was also sent to the room shows in the room's list too.
      add :also_in_room, :boolean, null: false, default: false
      # Kept on the parent in the same transaction as each reply, so a page
      # of the room shows its threads without a query per message.
      add :reply_count, :integer, null: false, default: 0
      add :last_reply_at, :utc_datetime_usec
      add :last_replier_id, references(:members, on_delete: :nilify_all)
    end

    # A thread's replies are read in id order.
    create index(:messages, [:parent_id, :id])

    create table(:thread_follows) do
      add :member_id, references(:members, on_delete: :delete_all), null: false
      add :parent_id, references(:messages, on_delete: :delete_all), null: false
      # The newest reply this member has seen; 0 when none.
      add :last_read_reply_id, :integer, null: false, default: 0
      # False once the member stops following; kept so a new reply does not
      # make them follow again unless they post in the thread.
      add :following, :boolean, null: false, default: true

      timestamps(type: :utc_datetime)
    end

    create unique_index(:thread_follows, [:member_id, :parent_id])
    create index(:thread_follows, [:parent_id])
  end
end
