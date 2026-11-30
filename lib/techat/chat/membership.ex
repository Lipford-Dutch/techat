defmodule Techat.Chat.Membership do
  @moduledoc """
  A member's place in a room: when they last had it open, and the last
  message they have read there (nil when none).
  """
  use Ecto.Schema

  schema "memberships" do
    belongs_to :room, Techat.Chat.Room
    belongs_to :member, Techat.Accounts.Member
    field :last_viewed_at, :utc_datetime_usec
    field :last_read_message_id, :integer

    timestamps(type: :utc_datetime)
  end
end
