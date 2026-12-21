defmodule Techat.RoomAlerts.Hook do
  @moduledoc """
  An inbound room alert endpoint: a room, the agent member alerts are
  posted as, the Standard Webhooks secret a sender signs with, and the
  digest of a bearer token (`tch_`) for senders that cannot sign. Both are
  shown once when an owner makes it.
  """
  use Ecto.Schema

  @token_prefix "tch_"
  @token_length 43

  schema "room_alert_hooks" do
    field :name, :string
    field :token_hash, :binary, redact: true
    field :secret, :string, redact: true
    field :last_used_at, :utc_datetime
    field :broken_reason, :string, virtual: true
    belongs_to :room, Techat.Chat.Room
    belongs_to :agent, Techat.Accounts.Member
    belongs_to :created_by, Techat.Accounts.Member

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc "A new bearer token and its digest."
  def build_token do
    token = @token_prefix <> Techat.Base58Token.random(@token_length)
    {token, Techat.Base58Token.digest(token)}
  end

  @doc "The digest of a presented token, or `:error`."
  def hash_token(token), do: Techat.Base58Token.hash_token(@token_prefix, @token_length, token)
end
