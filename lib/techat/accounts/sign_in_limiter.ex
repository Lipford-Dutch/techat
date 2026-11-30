defmodule Techat.Accounts.SignInLimiter do
  @moduledoc """
  Counts failed sign-ins in fixed windows, in an ETS table, so guessing
  passwords is slow. Two kinds of key:

    * `{:pair, email_hash, address}`: one email from one address, limit 10.
      A success clears it.
    * `{:address, address}`: everything from one address, limit 50.

  There is no key for an email alone, so a stranger cannot lock someone out
  from elsewhere. Emails are keyed by a fixed-size hash, never their text,
  and the table has a row cap: when full, new keys are refused as rate
  limited rather than stored. Counts are lost on restart, which is fine.

  The table and its sweeping are `Techat.Limiter`'s; this module holds the
  sign-in rule.
  """

  alias Techat.Limiter

  @table __MODULE__

  @doc false
  def child_spec(_opts), do: Limiter.child_spec(name: @table, window: &window_seconds/0)

  @doc "The key for one email from one address. The email is normalised and hashed."
  def pair_key(email, address) when is_binary(email) and is_binary(address) do
    {:pair, :crypto.hash(:sha256, email |> String.trim() |> String.downcase()), address}
  end

  @doc "The key for everything from one address."
  def address_key(address) when is_binary(address), do: {:address, address}

  @doc """
  `:ok` when every key is under its limit, else `{:error, :rate_limited}`.
  Counts nothing. A key the table has no room for counts as limited.
  """
  def check(keys) when is_list(keys) do
    limited? =
      Enum.any?(keys, fn key ->
        Limiter.refused_as_full?(@table, key, window_seconds(), max_rows()) or
          Limiter.count(@table, key, window_seconds()) >= limit(key)
      end)

    if limited?, do: {:error, :rate_limited}, else: :ok
  end

  @doc "Adds one failure to each key, unless the table is full and the key new."
  def fail(keys) when is_list(keys) do
    for key <- keys, do: Limiter.hit(@table, key, window_seconds(), max_rows())
    :ok
  end

  @doc "Forgets a key's failures, after a successful sign-in."
  def clear(key), do: Limiter.clear(@table, key)

  @doc "Forgets every count. For tests."
  def reset, do: Limiter.reset(@table)

  @doc "How many rows the table holds."
  def size, do: Limiter.size(@table)

  defp max_rows, do: config(:max_rows, 100_000)

  defp limit({:pair, _, _}), do: config(:per_pair, 10)
  defp limit({:address, _}), do: config(:per_address, 50)
  @doc false
  def window_seconds, do: config(:window_seconds, 15 * 60)

  defp config(key, default) do
    :techat |> Application.get_env(__MODULE__, []) |> Keyword.get(key, default)
  end
end
