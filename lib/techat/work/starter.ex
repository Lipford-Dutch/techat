defmodule Techat.Work.Starter do
  @moduledoc "A member an agent's owner allows to ask that agent to start work."
  use Ecto.Schema

  schema "agent_starters" do
    belongs_to :agent, Techat.Accounts.Member
    belongs_to :member, Techat.Accounts.Member

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
