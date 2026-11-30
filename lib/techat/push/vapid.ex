defmodule Techat.Push.Vapid do
  @moduledoc """
  The `Authorization` header that proves a push comes from this install
  (VAPID, RFC 8292): a JSON Web Token signed with ES256 by the install's
  private key, naming the push service's origin, and the public key.
  """

  alias Techat.Push.Keys

  # How long a token is good for; push services accept at most 24 hours.
  @lifetime_seconds 12 * 60 * 60

  @doc """
  The header's value for a push to `endpoint`: `vapid t=<token>, k=<key>`.
  `subject` is a `mailto:` or `https:` address the push service can reach
  the install's operator at.
  """
  def header(%Keys{} = keys, endpoint, subject, now \\ System.system_time(:second)) do
    "vapid t=#{token(keys, audience(endpoint), subject, now)}, k=#{Keys.public_key_text(keys)}"
  end

  @doc "The origin of an endpoint, which a token names as its audience."
  def audience(endpoint) do
    %URI{scheme: scheme, host: host, port: port} = URI.parse(endpoint)
    default? = (scheme == "https" and port == 443) or (scheme == "http" and port == 80)
    if default?, do: "#{scheme}://#{host}", else: "#{scheme}://#{host}:#{port}"
  end

  defp token(keys, audience, subject, now) do
    header = encode(%{"typ" => "JWT", "alg" => "ES256"})
    claims = encode(%{"aud" => audience, "exp" => now + @lifetime_seconds, "sub" => subject})
    input = header <> "." <> claims

    signature =
      :crypto.sign(:ecdsa, :sha256, input, [keys.private_key, :prime256v1])
      |> raw_signature()

    input <> "." <> Base.url_encode64(signature, padding: false)
  end

  defp encode(map), do: map |> Jason.encode!() |> Base.url_encode64(padding: false)

  # Erlang signs in DER (a sequence of two integers); a JWT carries the two
  # as 32 bytes each, one after the other.
  defp raw_signature(der) do
    {:"ECDSA-Sig-Value", r, s} = :public_key.der_decode(:"ECDSA-Sig-Value", der)
    <<r::unsigned-big-256, s::unsigned-big-256>>
  end
end
