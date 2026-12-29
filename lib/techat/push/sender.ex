defmodule Techat.Push.Sender do
  @moduledoc """
  Sends one encrypted push to one push service and reports its HTTP status.
  The request is written by hand over Erlang's own `:ssl` (or `:gen_tcp`
  for the tests' loopback service), to the address `Techat.Push.Endpoint`
  checked, so a name cannot resolve to one address for the check and
  another for the send. One request, one response line, closed: no
  redirect is ever followed, and every step has a short time limit.
  """

  alias Techat.Push.{Encryption, Endpoint, Keys, Subscription, Vapid}

  # How long a push service keeps a push for a browser that is offline.
  @ttl_seconds 24 * 60 * 60

  @doc """
  Encrypts `payload` for the subscription and sends it. `{:ok, status}` with
  the push service's HTTP status, or `{:error, reason}` when the endpoint
  is refused (`Techat.Push.Endpoint.check/1`), the device's keys cannot be
  used (`:invalid_keys`), or the service could not be reached in time
  (`:timeout`).
  """
  def deliver(%Subscription{} = subscription, payload, %Keys{} = keys, subject)
      when is_binary(payload) do
    with {:ok, endpoint} <- Endpoint.check(subscription.endpoint),
         {:ok, body} <- encrypt(payload, subscription) do
      headers = [
        {"authorization", Vapid.header(keys, subscription.endpoint, subject)},
        {"ttl", Integer.to_string(@ttl_seconds)},
        {"content-encoding", "aes128gcm"},
        {"content-type", "application/octet-stream"},
        {"urgency", "high"}
      ]

      Techat.HTTPPost.post(endpoint, headers, body, Techat.Push)
    end
  end

  defp encrypt(payload, subscription) do
    case Encryption.encrypt(payload, subscription.p256dh, subscription.auth) do
      {:ok, body} -> {:ok, body}
      {:error, :invalid_key} -> {:error, :invalid_keys}
      {:error, reason} -> {:error, reason}
    end
  end
end
