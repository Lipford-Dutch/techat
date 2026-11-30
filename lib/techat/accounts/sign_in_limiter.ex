defmodule Techat.Accounts.SignInLimiter do
  @moduledoc """
  Counts failed sign-ins in fixed windows, in an ETS table, so guessing
  passwords is slow. Two kinds of key:

    * `{:pair, email_hash, address}`: one email from one address, limit 10.
      A success clears it.
    * `{:address, address}`: everything from one address, limit 50.

  An IPv6 address counts by its /64, an IPv4 address by itself. There is no
  key for an email alone, so a stranger cannot lock someone out from
  elsewhere. Emails are keyed by a fixed-size hash, never their text.

  The table has a row cap (`max_rows`). When it is full, the rows of
  earlier windows are evicted first; only if none can be, a new key is
  refused as rate limited rather than stored, so failures are never
  uncounted. A sign-in whose email has never failed from that address is
  not refused merely because the table is full: it has a small allowance of
  its own above the cap (`reserve_rows`), so someone filling the table does
  not lock out the owner. Counts are lost on restart, which is fine.

  The table and its sweeping are `Techat.Limiter`'s; this module holds the
  sign-in rule.
  """

  alias Techat.Limiter

  @table __MODULE__

  @doc false
  def child_spec(_opts), do: Limiter.child_spec(name: @table, window: &window_seconds/0)

  @doc """
  The key for one email from one address (its /64 for IPv6). The email is
  normalised and hashed.
  """
  def pair_key(email, address) when is_binary(email) and is_binary(address) do
    {:pair, :crypto.hash(:sha256, email |> String.trim() |> String.downcase()), group(address)}
  end

  @doc "The key for everything from one address: an IPv4 address, or an IPv6 /64."
  def address_key(address) when is_binary(address), do: {:address, group(address)}

  # One IPv6 network hands its machines a /64, so counting by the single
  # address would give one person billions of fresh counts.
  defp group(address) do
    case :inet.parse_strict_address(String.to_charlist(address)) do
      {:ok, {0, 0, 0, 0, 0, 0xFFFF, high, low}} ->
        :inet.ntoa({div(high, 256), rem(high, 256), div(low, 256), rem(low, 256)}) |> to_string()

      {:ok, {a, b, c, d, _, _, _, _}} ->
        to_string(:inet.ntoa({a, b, c, d, 0, 0, 0, 0})) <> "/64"

      _ ->
        address
    end
  end

  @doc """
  `:ok` when every key is under its limit, else `{:error, :rate_limited}`.
  Counts nothing. A key with no row is under its limit, unless there is no
  room to count it should it fail (see the moduledoc).
  """
  def check(keys) when is_list(keys) do
    cap = cap(keys)

    limited? =
      Enum.any?(keys, fn key ->
        (not Limiter.row?(@table, key, window_seconds()) and not room?(cap)) or
          Limiter.count(@table, key, window_seconds()) >= limit(key)
      end)

    if limited?, do: {:error, :rate_limited}, else: :ok
  end

  @doc "Adds one failure to each key, unless there is no room for a new key."
  def fail(keys) when is_list(keys) do
    cap = cap(keys)

    for key <- keys do
      if not Limiter.row?(@table, key, window_seconds()), do: room?(cap)
      Limiter.hit(@table, key, window_seconds(), cap)
    end

    :ok
  end

  # A sign-in whose email has never failed from this address may use the
  # allowance above the cap; anything else stops at the cap.
  defp cap([{:pair, _, _} = pair | _]) do
    if Limiter.row?(@table, pair, window_seconds()),
      do: max_rows(),
      else: max_rows() + reserve_rows()
  end

  defp cap(_keys), do: max_rows()

  # Room for a new row under `cap`, after evicting the rows of earlier
  # windows if the table is full (sign-in counts read this window only).
  defp room?(cap) do
    Limiter.size(@table) < cap or
      (Limiter.evict_old(@table, window_seconds()) > 0 and Limiter.size(@table) < cap)
  end

  @doc "Forgets a key's failures, after a successful sign-in."
  def clear(key), do: Limiter.clear(@table, key)

  @doc "Forgets every count. For tests."
  def reset, do: Limiter.reset(@table)

  @doc "How many rows the table holds."
  def size, do: Limiter.size(@table)

  defp max_rows, do: config(:max_rows, 100_000)
  defp reserve_rows, do: config(:reserve_rows, 1_000)

  defp limit({:pair, _, _}), do: config(:per_pair, 10)
  defp limit({:address, _}), do: config(:per_address, 50)
  @doc false
  def window_seconds, do: config(:window_seconds, 15 * 60)

  defp config(key, default) do
    :techat |> Application.get_env(__MODULE__, []) |> Keyword.get(key, default)
  end
end
