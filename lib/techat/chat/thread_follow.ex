defmodule Techat.Chat.ThreadFollow do
  @moduledoc """
  A member following a thread: the newest reply they have seen, and whether
  they still follow it. Their unread replies are the others' replies after it.
  """
  use Ecto.Schema

  schema "thread_follows" do
    belongs_to :member, Techat.Accounts.Member
    belongs_to :parent, Techat.Chat.Message
    field :last_read_reply_id, :integer, default: 0
    field :following, :boolean, default: true

    timestamps(type: :utc_datetime)
  end
end
