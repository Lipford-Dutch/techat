defmodule Techat.Repo.Migrations.AddGettingStartedToMembers do
  use Ecto.Migration

  # When a person finished or dismissed the getting-started strip in
  # `general`; nil while it still shows. Additive and nullable: every
  # existing person sees it once, until they finish or dismiss it.
  def change do
    alter table(:members) do
      add :getting_started_done_at, :utc_datetime
    end
  end
end
