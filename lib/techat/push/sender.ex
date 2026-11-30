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

  # Time limits; the tests shorten them under `Techat.Push` in the config.
  @connect_ms 5_000
  @response_ms 10_000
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

      post(endpoint, headers, body)
    end
  end

  defp encrypt(payload, subscription) do
    case Encryption.encrypt(payload, subscription.p256dh, subscription.auth) do
      {:ok, body} -> {:ok, body}
      {:error, :invalid_key} -> {:error, :invalid_keys}
      {:error, reason} -> {:error, reason}
    end
  end

  defp post(%Endpoint{} = endpoint, headers, body) do
    request = [
      "POST ",
      endpoint.path,
      " HTTP/1.1\r\n",
      "host: ",
      Endpoint.authority(endpoint.scheme, endpoint.host, endpoint.port),
      "\r\n",
      Enum.map(headers, fn {name, value} -> [name, ": ", value, "\r\n"] end),
      "content-length: ",
      Integer.to_string(byte_size(body)),
      "\r\nconnection: close\r\n\r\n",
      body
    ]

    with {:ok, socket} <- connect(endpoint) do
      try do
        with :ok <- send_all(socket, request) do
          read_status(socket)
        end
      after
        close(socket)
      end
    end
  end

  defp connect(%Endpoint{scheme: "https"} = endpoint) do
    options = [
      :binary,
      active: false,
      packet: :http_bin,
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      server_name_indication: sni(endpoint.host),
      customize_hostname_check: [
        match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
      ]
    ]

    :ssl.connect(endpoint.ip, endpoint.port, options, limit(:connect_ms, @connect_ms))
  end

  defp connect(%Endpoint{scheme: "http"} = endpoint) do
    :gen_tcp.connect(
      endpoint.ip,
      endpoint.port,
      [:binary, active: false, packet: :http_bin],
      limit(:connect_ms, @connect_ms)
    )
  end

  # A plain TCP socket is a port; a TLS one is not.
  defp send_all(socket, data) when is_port(socket), do: :gen_tcp.send(socket, data)
  defp send_all(socket, data), do: :ssl.send(socket, data)

  defp read_status(socket) do
    result =
      if is_port(socket),
        do: :gen_tcp.recv(socket, 0, limit(:response_ms, @response_ms)),
        else: :ssl.recv(socket, 0, limit(:response_ms, @response_ms))

    case result do
      {:ok, {:http_response, _version, status, _reason}} -> {:ok, status}
      {:ok, _other} -> {:error, :bad_response}
      {:error, reason} -> {:error, reason}
    end
  end

  # An address written as the host is checked against the certificate as
  # an address; a name is sent as the server name and checked as one.
  defp sni(host) do
    case :inet.parse_address(String.to_charlist(host)) do
      {:ok, _ip} -> :disable
      _ -> String.to_charlist(host)
    end
  end

  defp limit(key, default),
    do: :techat |> Application.get_env(Techat.Push, []) |> Keyword.get(key, default)

  defp close(socket) when is_port(socket), do: :gen_tcp.close(socket)
  defp close(socket), do: :ssl.close(socket)
end
