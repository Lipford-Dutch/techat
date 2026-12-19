defmodule Techat.Chat.Reaction do
  @moduledoc """
  One member's reaction to a message: a key from the palette in
  `Techat.Chat.Reactions`, never free text. Written and removed only by
  `Techat.Chat.toggle_reaction/3`.
  """
  use Ecto.Schema

  schema "message_reactions" do
    belongs_to :message, Techat.Chat.Message
    belongs_to :member, Techat.Accounts.Member
    field :reaction, :string

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
