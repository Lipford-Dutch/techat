defmodule Techat.Repo.Migrations.AddSessionToPushSubscriptions do
  use Ecto.Migration

  # A push device belongs to the session that turned it on: ending that
  # session (signing out, a password change, a reset, a deactivation)
  # deletes the device with it. Devices saved before this have no session
  # and stay until their browser signs out.
  def change do
    alter table(:push_subscriptions) do
      add :session_token_id, references(:members_tokens, on_delete: :delete_all)
    end

    create index(:push_subscriptions, [:session_token_id])
  end
end
