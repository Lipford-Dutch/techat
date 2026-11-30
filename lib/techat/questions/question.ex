defmodule Techat.Questions.Question do
  @moduledoc """
  A question an agent asked a named person in a room. `message` is the post
  that asks it; `status` is `waiting`, `answered` or `withdrawn`. Once
  answered, `answer` is the asked person's first reply in its thread.
  """
  use Ecto.Schema

  schema "questions" do
    belongs_to :message, Techat.Chat.Message
    belongs_to :room, Techat.Chat.Room
    belongs_to :agent, Techat.Accounts.Member
    belongs_to :asked, Techat.Accounts.Member
    belongs_to :answer, Techat.Chat.Message
    field :status, :string, default: "waiting"
    field :closed_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  @doc "True while nobody has answered and the agent has not withdrawn it."
  def waiting?(%__MODULE__{status: "waiting"}), do: true
  def waiting?(_), do: false
end
