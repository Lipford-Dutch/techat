defmodule Techat.Work.ConnectorToken do
  @moduledoc """
  A connector token: `tcc_` and 43 random base58 characters (about 252
  bits), shown once and stored only as the SHA-256 digest of the whole
  value. Also the claim a hand-out carries: 32 base58 characters, stored
  the same way. The characters come from `Techat.Base58Token`.
  """

  alias Techat.Base58Token

  @prefix "tcc_"
  @length 43
  @claim_length 32

  @doc "A new token: the value to show once and its digest to store."
  def build do
    token = @prefix <> Base58Token.random(@length)
    {token, digest(token)}
  end

  @doc "A new claim: the value to send once and its digest to store."
  def build_claim do
    claim = Base58Token.random(@claim_length)
    {claim, digest(claim)}
  end

  @doc """
  The digest a presented token is looked up by, or `:error` when the value
  cannot be a token (wrong prefix, length or alphabet).
  """
  def hash_token(token), do: Base58Token.hash_token(@prefix, @length, token)

  @doc "The digest of a value."
  defdelegate digest(value), to: Base58Token
end
