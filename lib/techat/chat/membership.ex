defmodule Techat.Chat.Membership do
  @moduledoc """
  A member's place in a room: when they last had it open, the last
  message they have read there (nil when none), and how the room notifies
  them. The levels, as stored: `everything` (Every message: a push for
  each message by someone else), `all` (Default: mentions and questions
  notify, everything counts as unread), `mentions` (Mentions only) and
  `muted`. A direct message notifies each message already, so it is never
  `everything`.
  """
  use Ecto.Schema

  schema "memberships" do
    belongs_to :room, Techat.Chat.Room
    belongs_to :member, Techat.Accounts.Member
    field :notification_level, :string, default: "all"
    field :last_viewed_at, :utc_datetime_usec
    field :last_read_message_id, :integer
    field :hidden_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  @levels ~w(everything all mentions muted)

  @doc "The levels a room's notifications may be on, most first."
  def levels, do: @levels

  def notification_changeset(membership, level) do
    membership
    |> Ecto.Changeset.cast(%{notification_level: level}, [:notification_level])
    |> Ecto.Changeset.validate_required([:notification_level])
    |> Ecto.Changeset.validate_inclusion(:notification_level, @levels)
  end
end
