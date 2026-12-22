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
    field :choices, {:array, :string}
    field :status, :string, default: "waiting"
    field :closed_at, :utc_datetime_usec
    # Set when it was withdrawn for the agent rather than by it.
    field :withdrawn_reason, :string
    # Set on read: false when the asking agent may no longer read the room,
    # so its texts and the answer's author are withheld.
    field :room_available, :boolean, virtual: true, default: true

    timestamps(type: :utc_datetime_usec)
  end

  @reasons ~w(agent_revoked agent_removed owner_deactivated asked_left asked_deactivated room_archived message_deleted)

  @doc "The reasons a question is withdrawn for the agent."
  def withdrawn_reasons, do: @reasons

  @doc "Why a withdrawn question was withdrawn, in words, or nil when the agent did it."
  def withdrawn_text("agent_revoked"), do: "The agent was revoked."
  def withdrawn_text("agent_removed"), do: "The agent was taken out of the room."
  def withdrawn_text("owner_deactivated"), do: "The agent's owner was deactivated."
  def withdrawn_text("asked_left"), do: "The person asked left the room."
  def withdrawn_text("asked_deactivated"), do: "The person asked was deactivated."
  def withdrawn_text("room_archived"), do: "The room was archived."
  def withdrawn_text("message_deleted"), do: "Its message was removed."
  def withdrawn_text(_), do: nil

  @doc "True while nobody has answered and the agent has not withdrawn it."
  def waiting?(%__MODULE__{status: "waiting"}), do: true
  def waiting?(_), do: false
end
