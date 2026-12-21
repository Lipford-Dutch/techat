defmodule Techat.Repo.Migrations.AddRoomTopicAndMembershipHidden do
  use Ecto.Migration

  def change do
    alter table(:rooms) do
      add :topic, :string
    end

    alter table(:memberships) do
      add :hidden_at, :utc_datetime
    end
  end
end
