defmodule Techat.Accounts.Invite do
  @moduledoc """
  A link the owner makes so one person can join. It works once, expires after
  seven days and can be revoked. Only the SHA-256 hash of its token is stored.
  It makes a member, or a guest who lands in the rooms it names.
  """
  use Ecto.Schema

  @validity_in_days 7

  schema "invites" do
    field :token_hash, :binary, redact: true
    field :expires_at, :utc_datetime
    field :used_at, :utc_datetime
    field :revoked_at, :utc_datetime
    # The role the link makes, `member` or `guest`, and for a guest the
    # rooms they land in (open or private, never a direct message).
    field :role, :string, default: "member"
    field :room_ids, {:array, :integer}
    belongs_to :created_by, Techat.Accounts.Member
    belongs_to :member, Techat.Accounts.Member

    timestamps(type: :utc_datetime)
  end

  @doc "Days an invite link works."
  def validity_in_days, do: @validity_in_days

  @doc "True while the link can still be used."
  def pending?(%__MODULE__{used_at: nil, revoked_at: nil, expires_at: expires_at}) do
    DateTime.after?(expires_at, DateTime.utc_now())
  end

  def pending?(_), do: false
end
