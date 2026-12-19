defmodule Techat.Repo.Migrations.AddConnectorMachineAndProgress do
  use Ecto.Migration

  def change do
    # Connector v1.1: the machine a connector last named (X-Connector-Machine),
    # which machine took each request, and the latest progress line a running
    # session reported, with when.
    alter table(:connectors) do
      add :machine, :string
    end

    alter table(:work_requests) do
      add :machine, :string
      add :progress, :string
      add :progress_kind, :string
      add :progress_at, :utc_datetime
    end
  end
end
