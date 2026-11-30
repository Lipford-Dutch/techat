defmodule Techat.Chat.Membership do
  @moduledoc "A member's place in a room, and when they last had it open."
  use Ecto.Schema

  schema "memberships" do
    belongs_to :room, Techat.Chat.Room
    belongs_to :member, Techat.Accounts.Member
    field :last_viewed_at, :utc_datetime_usec

    timestamps(type: :utc_datetime)
  end
end
