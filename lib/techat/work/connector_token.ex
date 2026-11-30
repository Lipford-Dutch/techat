defmodule Techat.Work.ConnectorToken do
  @moduledoc """
  A connector token: `tcc_` and 43 random base58 characters (about 252
  bits), shown once and stored only as the SHA-256 digest of the whole
  value. Also the claim a hand-out carries: 32 base58 characters, stored
  the same way.
  """

  @prefix "tcc_"
  @length 43
  @claim_length 32
  @alphabet ~c"123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
  @alphabet_set MapSet.new(@alphabet)

  @doc "A new token: the value to show once and its digest to store."
  def build do
    token = @prefix <> random(@length)
    {token, digest(token)}
  end

  @doc "A new claim: the value to send once and its digest to store."
  def build_claim do
    claim = random(@claim_length)
    {claim, digest(claim)}
  end

  @doc """
  The digest a presented token is looked up by, or `:error` when the value
  cannot be a token (wrong prefix, length or alphabet).
  """
  def hash_token(@prefix <> rest = token) when byte_size(rest) == @length do
    if rest |> String.to_charlist() |> Enum.all?(&MapSet.member?(@alphabet_set, &1)),
      do: {:ok, digest(token)},
      else: :error
  end

  def hash_token(_), do: :error

  @doc "The digest of a value."
  def digest(value) when is_binary(value), do: :crypto.hash(:sha256, value)

  # Each character from one random byte, skipping bytes past the largest
  # multiple of 58 so every character is equally likely.
  defp random(count), do: random(count, [])

  defp random(0, acc), do: List.to_string(acc)

  defp random(count, acc) do
    {count, acc} =
      :crypto.strong_rand_bytes(count * 2)
      |> :binary.bin_to_list()
      |> Enum.reduce({count, acc}, fn
        _byte, {0, acc} -> {0, acc}
        byte, {n, acc} when byte < 232 -> {n - 1, [Enum.at(@alphabet, rem(byte, 58)) | acc]}
        _byte, state -> state
      end)

    random(count, acc)
  end
end
