defmodule TechatWeb.RemoteIp do
  @moduledoc """
  Finds the client's address, and whether it used HTTPS, behind a reverse
  proxy or tunnel.

  `TECHAT_TRUSTED_PROXIES` lists the proxies (addresses or CIDR ranges,
  comma-separated; empty by default). Only when a request comes straight
  from one of them is `X-Forwarded-For` read: the right-most address in it
  that is not itself a trusted proxy becomes `conn.remote_ip`. Entries to its
  left were written by the client and could be anything, so they never win.
  Unset, the header is ignored. A malformed header leaves the address alone.

  From a trusted proxy, `X-Forwarded-Proto: https` also marks the request
  as HTTPS (`conn.scheme`), so its cookies are `Secure`. From anyone else
  the header is ignored. Nothing here redirects, so a tunnel that speaks
  plain HTTP to the app can never cause a redirect loop.

  The app listens on `::`, so an IPv4 peer arrives as an IPv4-mapped IPv6
  address (`::ffff:10.0.0.1`). Such an address, wherever it comes from, is
  that IPv4 address.
  """
  @behaviour Plug

  import Bitwise

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    trusted = trusted()
    conn = %{conn | remote_ip: unmap(conn.remote_ip)}
    forwarded = Plug.Conn.get_req_header(conn, "x-forwarded-for")
    conn = forwarded_proto(conn, trusted?(conn.remote_ip, trusted))
    %{conn | remote_ip: client_ip(conn.remote_ip, forwarded, trusted)}
  end

  # The scheme the client used, as the proxy reports it. Only a trusted
  # proxy's word counts, and only its last value (the one it wrote).
  defp forwarded_proto(conn, false), do: conn

  defp forwarded_proto(conn, true) do
    proto =
      conn
      |> Plug.Conn.get_req_header("x-forwarded-proto")
      |> Enum.flat_map(&String.split(&1, ","))
      |> List.last()

    case proto && String.downcase(String.trim(proto)) do
      "https" -> %{conn | scheme: :https, port: 443}
      "http" -> %{conn | scheme: :http}
      _ -> conn
    end
  end

  @forwarding_headers ~w(x-forwarded-for forwarded x-real-ip cf-connecting-ip true-client-ip)

  @doc """
  True when the request comes from this machine itself: its address, after
  this plug (so a request a trusted proxy forwards is judged by the address
  it forwards), is loopback, and it carries no header that a proxy or a
  tunnel adds. A tunnel or proxy on this machine that is not trusted
  connects from loopback too; its forwarding header is what tells it apart,
  so it never makes the internet look local. A forwarder that adds no
  header (`ssh -R`, `socat`) cannot be told apart, which is why first run
  (`Techat.Accounts.SetupCode`) uses this only on a server whose starter
  opted in with `TECHAT_LOCAL_SETUP=true`.
  """
  def local?(%Plug.Conn{} = conn) do
    loopback?(conn.remote_ip) and
      not Enum.any?(@forwarding_headers, &(Plug.Conn.get_req_header(conn, &1) != []))
  end

  defp loopback?({127, _, _, _}), do: true
  defp loopback?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  defp loopback?(_), do: false

  @doc "The client address, given the peer, the X-Forwarded-For headers and the trusted ranges."
  def client_ip(peer, forwarded, trusted) do
    peer = unmap(peer)

    with true <- trusted?(peer, trusted),
         {:ok, hops} <- parse_hops(forwarded),
         [client | _] <- hops |> Enum.reverse() |> Enum.reject(&trusted?(&1, trusted)) do
      client
    else
      _ -> peer
    end
  end

  defp parse_hops(headers) do
    headers
    |> Enum.flat_map(&String.split(&1, ","))
    |> Enum.map(&String.trim/1)
    |> Enum.reduce_while({:ok, []}, fn hop, {:ok, acc} ->
      case String.valid?(hop) && :inet.parse_strict_address(String.to_charlist(hop)) do
        {:ok, ip} -> {:cont, {:ok, [unmap(ip) | acc]}}
        _ -> {:halt, :error}
      end
    end)
    |> case do
      {:ok, hops} -> {:ok, Enum.reverse(hops)}
      :error -> :error
    end
  end

  @doc "The trusted ranges, as parsed at start-up."
  def trusted, do: :persistent_term.get({__MODULE__, :trusted}, [])

  @doc """
  Parses and stores the `TECHAT_TRUSTED_PROXIES` value. Raises on an entry
  that is not an address or a CIDR range, so a typo stops the app at start.
  """
  def configure(value) do
    :persistent_term.put({__MODULE__, :trusted}, parse(value || ""))
  end

  @doc "Parses a comma-separated list of addresses and CIDR ranges."
  def parse(value) do
    value
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(&parse_range/1)
  end

  defp parse_range(entry) do
    {address, bits} =
      case String.split(entry, "/") do
        [address] -> {address, nil}
        [address, bits] -> {address, bits}
        _ -> bad(entry)
      end

    ip =
      case :inet.parse_strict_address(String.to_charlist(address)) do
        {:ok, ip} -> ip
        _ -> bad(entry)
      end

    size = tuple_size(ip) * if(tuple_size(ip) == 4, do: 8, else: 16)

    bits =
      case bits && Integer.parse(bits) do
        nil -> size
        {n, ""} when n >= 0 and n <= size -> n
        _ -> bad(entry)
      end

    range(ip, bits, size)
  end

  # A range of IPv4-mapped addresses (`::ffff:10.0.0.0/104`) is the IPv4 one.
  defp range({0, 0, 0, 0, 0, 0xFFFF, _, _} = ip, bits, 128) when bits >= 96,
    do: range(unmap(ip), bits - 96, 32)

  defp range(ip, bits, size),
    do: {tuple_size(ip), to_int(ip) >>> (size - bits), size - bits}

  defp unmap({0, 0, 0, 0, 0, 0xFFFF, high, low}),
    do: {high >>> 8, high &&& 0xFF, low >>> 8, low &&& 0xFF}

  defp unmap(ip), do: ip

  defp bad(entry) do
    raise ArgumentError,
          "TECHAT_TRUSTED_PROXIES has #{inspect(entry)}, which is not an address or a CIDR range"
  end

  defp trusted?(ip, ranges) do
    Enum.any?(ranges, fn {kind, prefix, shift} ->
      tuple_size(ip) == kind and to_int(ip) >>> shift == prefix
    end)
  end

  defp to_int(ip) do
    width = if tuple_size(ip) == 4, do: 8, else: 16
    ip |> Tuple.to_list() |> Enum.reduce(0, fn part, acc -> (acc <<< width) + part end)
  end
end
