defmodule Techat.Webhooks.Signature do
  @moduledoc """
  Standard Webhooks 1.0 signing (https://www.standardwebhooks.com). A
  secret is `whsec_` and the base64 of 32 random bytes; the bytes are the
  HMAC-SHA256 key. The signed content is `"<webhook-id>.<webhook-timestamp>.<body>"`,
  and `webhook-signature` carries `v1,<base64 signature>`, possibly several
  separated by spaces (a receiver accepts any one that matches).
  """

  @prefix "whsec_"
  # How far a timestamp may be from now, either way, in seconds.
  @tolerance 5 * 60

  @doc "A new signing secret, `whsec_...`."
  def new_secret, do: @prefix <> Base.encode64(:crypto.strong_rand_bytes(32))

  @doc "The prefix every signing secret starts with."
  def prefix, do: @prefix

  @doc "A fresh message id for the `webhook-id` header, `msg_...`."
  def new_id, do: "msg_" <> Techat.Base58Token.random(24)

  @doc """
  The three Standard Webhooks headers for `body`, signed with `secret`, as a
  list of `{name, value}`.
  """
  def headers(secret, id, timestamp, body) do
    [
      {"webhook-id", id},
      {"webhook-timestamp", Integer.to_string(timestamp)},
      {"webhook-signature", "v1," <> sign(secret, id, timestamp, body)}
    ]
  end

  @doc "The base64 signature of one message."
  def sign(secret, id, timestamp, body) do
    {:ok, key} = key(secret)
    :crypto.mac(:hmac, :sha256, key, "#{id}.#{timestamp}.#{body}") |> Base.encode64()
  end

  @doc """
  Checks a received message: `:ok`, or `{:error, reason}` with reason
  `:missing_headers`, `:stale` (the timestamp is more than five minutes off)
  or `:bad_signature`. Compared in constant time.
  """
  def verify(secret, id, timestamp, signatures, body, now \\ System.system_time(:second))

  def verify(secret, id, timestamp, signatures, body, now)
      when is_binary(id) and is_binary(timestamp) and is_binary(signatures) and id != "" do
    with {ts, ""} <- Integer.parse(timestamp),
         true <- abs(now - ts) <= @tolerance || {:error, :stale} do
      expected = sign(secret, id, ts, body)

      found =
        signatures
        |> String.split(" ", trim: true)
        |> Enum.any?(fn
          "v1," <> given -> Plug.Crypto.secure_compare(given, expected)
          _ -> false
        end)

      if found, do: :ok, else: {:error, :bad_signature}
    else
      {:error, _} = error -> error
      _ -> {:error, :missing_headers}
    end
  end

  def verify(_secret, _id, _timestamp, _signatures, _body, _now), do: {:error, :missing_headers}

  defp key(@prefix <> encoded), do: Base.decode64(encoded)
  defp key(_), do: :error
end
