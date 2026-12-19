defmodule Techat.Accounts.MemberToken do
  @moduledoc """
  A member's session tokens and one-time password reset tokens.

  A session token lives in the signed session cookie and is stored as is, so
  a session can be ended from the server. A reset token is shown once as a
  link; only its SHA-256 hash is stored.
  """
  use Ecto.Schema
  import Ecto.Query
  alias Techat.Accounts.MemberToken

  @rand_size 32
  @session_validity_in_days 30
  @reset_validity_in_hours 24

  schema "members_tokens" do
    field :token, :binary
    field :context, :string
    field :name, :string
    field :used_at, :utc_datetime
    belongs_to :member, Techat.Accounts.Member

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc "Days a session lasts without use."
  def session_validity_in_days, do: @session_validity_in_days

  @doc "A new session token and the record that stores it."
  def build_session_token(member) do
    token = :crypto.strong_rand_bytes(@rand_size)
    now = DateTime.utc_now(:second)
    {token, %MemberToken{token: token, context: "session", member_id: member.id, used_at: now}}
  end

  @doc """
  The query for the active member holding a session token used within the
  last #{@session_validity_in_days} days. Returns `{member, used_at}`.
  """
  def session_member_query(token) do
    from t in MemberToken,
      where: t.token == ^token and t.context == "session",
      where: t.used_at > ago(@session_validity_in_days, "day"),
      join: m in assoc(t, :member),
      where: is_nil(m.deactivated_at),
      select: {m, t.used_at}
  end

  @doc "A new reset token: the encoded value to show once and the hashed record to store."
  def build_reset_token(member) do
    token = :crypto.strong_rand_bytes(@rand_size)

    {Base.url_encode64(token, padding: false),
     %MemberToken{token: hash(token), context: "reset_password", member_id: member.id}}
  end

  @doc """
  The query for an unexpired reset token, by the encoded value from the link.
  Returns `{:ok, query}` or `:error` when the value cannot be a token.
  """
  def reset_token_query(encoded) when is_binary(encoded) do
    with {:ok, token} <- decode(encoded) do
      query =
        from t in MemberToken,
          where: t.token == ^hash(token) and t.context == "reset_password",
          where: t.inserted_at > ago(@reset_validity_in_hours, "hour")

      {:ok, query}
    end
  end

  def reset_token_query(_), do: :error

  @doc "Decodes a token from a link. Anything but 32 random bytes is refused."
  def decode(encoded) when is_binary(encoded) do
    case Base.url_decode64(encoded, padding: false) do
      {:ok, <<_::binary-size(@rand_size)>> = token} -> {:ok, token}
      _ -> :error
    end
  end

  def decode(_), do: :error

  @doc "The SHA-256 hash under which a one-time token is stored."
  def hash(token), do: :crypto.hash(:sha256, token)
end
