defmodule Techat.Repo.Migrations.CreateWorkRequestDeclines do
  use Ecto.Migration

  def change do
    create table(:work_request_declines) do
      add :work_request_id, references(:work_requests, on_delete: :delete_all), null: false
      add :connector_id, references(:connectors, on_delete: :delete_all), null: false
      add :reason, :string, null: false
      add :inserted_at, :utc_datetime, null: false
    end

    create unique_index(:work_request_declines, [:work_request_id, :connector_id])
  end
end
