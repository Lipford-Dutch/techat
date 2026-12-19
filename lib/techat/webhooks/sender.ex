defmodule Techat.Webhooks.Sender do
  @moduledoc """
  Sends one webhook request and reports the HTTP status. Like
  `Techat.Push.Sender`, the request is written by hand over Erlang's
  `:ssl` (or `:gen_tcp` for `http`), to the address
  `Techat.Webhooks.Target` checked: one request, one status line, closed,
  no redirect ever followed, short time limits.
  """

  alias Techat.Push.Endpoint
  alias Techat.Webhooks.Target

  @connect_ms 5_000
  @response_ms 10_000

  @doc "`{:ok, status}` or `{:error, reason}`."
  def post(%Target{} = target, headers, body) when is_binary(body) do
    request = [
      "POST ",
      target.path,
      " HTTP/1.1\r\n",
      "host: ",
      Endpoint.authority(target.scheme, target.host, target.port),
      "\r\n",
      Enum.map(headers, fn {name, value} -> [name, ": ", value, "\r\n"] end),
      "content-length: ",
      Integer.to_string(byte_size(body)),
      "\r\nconnection: close\r\n\r\n",
      body
    ]

    with {:ok, socket} <- connect(target) do
      try do
        with :ok <- send_all(socket, request), do: read_status(socket)
      after
        close(socket)
      end
    end
  end

  defp connect(%Target{scheme: "https"} = target) do
    options = [
      :binary,
      active: false,
      packet: :http_bin,
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      server_name_indication: sni(target.host),
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]

    :ssl.connect(target.ip, target.port, options, limit(:connect_ms, @connect_ms))
  end

  defp connect(%Target{scheme: "http"} = target) do
    :gen_tcp.connect(
      target.ip,
      target.port,
      [:binary, active: false, packet: :http_bin],
      limit(:connect_ms, @connect_ms)
    )
  end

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

  defp sni(host) do
    case :inet.parse_address(String.to_charlist(host)) do
      {:ok, _ip} -> :disable
      _ -> String.to_charlist(host)
    end
  end

  defp limit(key, default),
    do: :techat |> Application.get_env(Techat.Webhooks, []) |> Keyword.get(key, default)

  defp close(socket) when is_port(socket), do: :gen_tcp.close(socket)
  defp close(socket), do: :ssl.close(socket)
end
