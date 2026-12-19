defmodule Techat.Accounts.AgentToken do
  @moduledoc """
  An agent's token: 32 random bytes, shown once as `tca_` and the bytes in
  URL-safe Base64, stored only as their SHA-256 hash in `members_tokens`
  (context `agent`). Each named token’s last use is
  written at most once a minute.

  A presented token is found by an equality lookup on the SHA-256 of its
  bytes, through the unique index. There is no separate constant-time
  compare: the lookup compares hashes, and someone guessing cannot steer
  a hash's bytes, so how long the lookup takes tells them nothing about the
  token (the same reasoning as reset links, `Techat.Accounts.MemberToken`).
  """

  import Ecto.Query
  alias Techat.Accounts.{Member, MemberToken}

  @prefix "tca_"
  @rand_size 32
  # "tca_" and 43 characters of unpadded Base64 for 32 bytes.
  @token_length 47
  @touch_after_seconds 60

  @doc "A new token for the agent: the value to show once and the hashed record to store."
  def build(%Member{id: id}, name \\ "primary") do
    bytes = :crypto.strong_rand_bytes(@rand_size)

    {@prefix <> Base.url_encode64(bytes, padding: false),
     %MemberToken{token: MemberToken.hash(bytes), context: "agent", name: name, member_id: id}}
  end

  @doc """
  The hash a presented token is looked up by, or `:error` when the value
  cannot be a token (wrong prefix, length or alphabet). Only the one
  spelling a token is shown in is accepted: unpadded Base64 lets the last
  character carry unused bits, so a value is decoded, encoded again and
  must come back the same. Nothing longer than a token is decoded.
  """
  def hash_token(@prefix <> encoded = token) when byte_size(token) == @token_length do
    with {:ok, <<_::binary-size(@rand_size)>> = bytes} <-
           Base.url_decode64(encoded, padding: false),
         ^encoded <- Base.url_encode64(bytes, padding: false) do
      {:ok, MemberToken.hash(bytes)}
    else
      _ -> :error
    end
  end

  def hash_token(_), do: :error

  @doc "The query for the token record with this hash and its agent."
  def lookup(hash) do
    from(t in MemberToken,
      join: m in Member,
      on: m.id == t.member_id and m.kind == "agent",
      where: t.token == ^hash and t.context == "agent",
      select: {t, m}
    )
  end

  @doc "Marks the token used now, unless it was marked in the last minute."
  def touch(%MemberToken{id: id, used_at: used_at}) do
    now = DateTime.utc_now(:second)

    if is_nil(used_at) or DateTime.diff(now, used_at) >= @touch_after_seconds do
      Techat.Repo.update_all(from(t in MemberToken, where: t.id == ^id), set: [used_at: now])
    end

    :ok
  end
end
