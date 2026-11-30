defmodule Techat.Repo.Migrations.AddQuestionWithdrawnReason do
  use Ecto.Migration

  def change do
    # Why a question was withdrawn when the agent did not withdraw it itself:
    # the agent was revoked or taken out of the room, or the person asked
    # left the room or was deactivated. Nil otherwise.
    alter table(:questions) do
      add :withdrawn_reason, :string
    end
  end
end
