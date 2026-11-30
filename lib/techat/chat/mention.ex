defmodule Techat.Chat.Mention do
  @moduledoc "A member a message mentions, by id. Written with the message, never from text alone."
  use Ecto.Schema

  schema "mentions" do
    belongs_to :message, Techat.Chat.Message
    belongs_to :member, Techat.Accounts.Member

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
