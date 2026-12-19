defmodule Techat.Repo.Migrations.AddQuestionChoices do
  use Ecto.Migration

  def change do
    alter table(:questions) do
      add :choices, {:array, :string}
    end
  end
end
