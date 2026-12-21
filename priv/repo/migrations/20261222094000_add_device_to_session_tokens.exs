defmodule Techat.Repo.Migrations.AddDeviceToSessionTokens do
  use Ecto.Migration

  # What a session was signed in with and when it was last used, for the
  # profile's "Signed-in devices". Both may be empty: sessions from before
  # this have neither until they are next used.
  def change do
    alter table(:members_tokens) do
      add :user_agent, :string
      add :last_active_at, :utc_datetime
    end
  end
end
