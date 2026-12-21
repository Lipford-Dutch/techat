defmodule Techat.Repo.Migrations.AddForNameToInvites do
  use Ecto.Migration

  # Who an invite is for, as the owner wrote it ("Sam"), shown in Pending
  # invites and on the invite page. Optional: older invites have none.
  def change do
    alter table(:invites) do
      add :for_name, :string
    end
  end
end
