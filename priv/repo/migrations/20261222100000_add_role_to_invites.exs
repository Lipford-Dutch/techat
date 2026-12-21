defmodule Techat.Repo.Migrations.AddRoleToInvites do
  use Ecto.Migration

  # An invite says which role it makes (`member` or `guest`) and, for a
  # guest, the rooms they land in. Additive: old invites make members.
  def change do
    alter table(:invites) do
      add :role, :string, null: false, default: "member"
      add :room_ids, {:array, :integer}
    end
  end
end
