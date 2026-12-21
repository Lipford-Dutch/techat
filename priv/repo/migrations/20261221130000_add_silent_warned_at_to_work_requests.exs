defmodule Techat.Repo.Migrations.AddSilentWarnedAtToWorkRequests do
  use Ecto.Migration

  def change do
    alter table(:work_requests) do
      add :silent_warned_at, :utc_datetime
    end
  end
end
