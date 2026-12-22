defmodule Techat.Repo.Migrations.AddProgressIntervalToWorkRequests do
  use Ecto.Migration

  # How often the connector that started a request said it reports
  # progress, in seconds; null when it said nothing (60 is assumed).
  def change do
    alter table(:work_requests) do
      add :progress_interval_seconds, :integer
    end
  end
end
