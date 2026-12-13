defmodule Techat.Base58Token do
  @moduledoc """
  Random secrets in base58 (no `0`, `O`, `I` or `l`), each character from
  one random byte so every character is equally likely, and the SHA-256
  digest they are stored and looked up by. Connector tokens (`tcc_`) and
  personal access tokens (`tcp_`) are a prefix and 43 of these characters,
  about 252 bits.
  """

  @alphabet ~c"123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
  @alphabet_set MapSet.new(@alphabet)

  @doc "`count` random base58 characters."
  def random(count) when is_integer(count) and count >= 0, do: random(count, [])

  @doc """
  The digest of `token` when it is `prefix` and exactly `length` base58
  characters, else `:error`.
  """
  def hash_token(prefix, length, token) when is_binary(token) do
    with ^prefix <> rest <- token,
         true <- byte_size(rest) == length,
         true <- rest |> :binary.bin_to_list() |> Enum.all?(&MapSet.member?(@alphabet_set, &1)) do
      {:ok, digest(token)}
    else
      _ -> :error
    end
  end

  def hash_token(_prefix, _length, _token), do: :error

  @doc "The SHA-256 digest of a value."
  def digest(value) when is_binary(value), do: :crypto.hash(:sha256, value)

  # Skips bytes past the largest multiple of 58 (232) so the remainder is
  # uniform.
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
