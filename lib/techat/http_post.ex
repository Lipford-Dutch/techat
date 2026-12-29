defmodule Techat.HTTPPost do
  @moduledoc """
  Sends one POST to the IP already checked by the push or webhook caller.
  Reads only the response status and closes the socket without following redirects.
  """

  alias Techat.Push.Endpoint
  alias Techat.Webhooks.Target

  @connect_ms 5_000
  @response_ms 10_000

  def post(endpoint, headers, body, settings)
      when is_struct(endpoint, Endpoint) or is_struct(endpoint, Target) do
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

    with {:ok, socket} <- connect(endpoint, settings) do
      transport = if is_port(socket), do: :gen_tcp, else: :ssl

      try do
        with :ok <- transport.send(socket, request) do
          read_status(transport, socket, settings)
        end
      after
        transport.close(socket)
      end
    end
  end

  defp connect(%{scheme: "https"} = endpoint, settings) do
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

    :ssl.connect(endpoint.ip, endpoint.port, options, limit(settings, :connect_ms, @connect_ms))
  end

  defp connect(%{scheme: "http"} = endpoint, settings) do
    :gen_tcp.connect(
      endpoint.ip,
      endpoint.port,
      [:binary, active: false, packet: :http_bin],
      limit(settings, :connect_ms, @connect_ms)
    )
  end

  defp read_status(transport, socket, settings) do
    case transport.recv(socket, 0, limit(settings, :response_ms, @response_ms)) do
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

  defp limit(settings, key, default),
    do: :techat |> Application.get_env(settings, []) |> Keyword.get(key, default)
end
