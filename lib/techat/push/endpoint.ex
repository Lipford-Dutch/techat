defmodule Techat.Push.Endpoint do
  @moduledoc """
  Which push service addresses techat will contact. An endpoint must be
  `https`, and its host must resolve only to public addresses (the table
  below), so a subscription cannot make the server call inside the network
  it runs in. The check runs when a subscription is saved and again before
  each send, and the send connects to the address that was checked.

  Tests open the rule to `http` on loopback for a fake push service
  (`allow_loopback: true` under `Techat.Push` in the config), and may name a
  resolver (`resolver:`, a function from a host to a list of addresses).
  """

  import Bitwise

  defstruct [:scheme, :host, :port, :path, :ip]

  # Never contacted: the IANA special-purpose address registries (IPv4 and
  # IPv6, as of 2026-11-30), every range not globally reachable, plus
  # relays and translators that would carry the request somewhere else.
  # `{address, prefix length}`.
  @blocked_v4 [
    # "This network"
    {{0, 0, 0, 0}, 8},
    # Private use
    {{10, 0, 0, 0}, 8},
    # Shared address space (carrier-grade NAT)
    {{100, 64, 0, 0}, 10},
    # Loopback
    {{127, 0, 0, 0}, 8},
    # Link-local (cloud metadata services live here)
    {{169, 254, 0, 0}, 16},
    # Azure's host agent and metadata, reachable only from inside Azure
    {{168, 63, 129, 16}, 32},
    # Private use
    {{172, 16, 0, 0}, 12},
    # IETF protocol assignments
    {{192, 0, 0, 0}, 24},
    # Documentation (TEST-NET-1)
    {{192, 0, 2, 0}, 24},
    # 6to4 relay anycast (deprecated)
    {{192, 88, 99, 0}, 24},
    # Private use
    {{192, 168, 0, 0}, 16},
    # Benchmarking
    {{198, 18, 0, 0}, 15},
    # Documentation (TEST-NET-2)
    {{198, 51, 100, 0}, 24},
    # Documentation (TEST-NET-3)
    {{203, 0, 113, 0}, 24},
    # Multicast
    {{224, 0, 0, 0}, 4},
    # Reserved, and the limited broadcast 255.255.255.255
    {{240, 0, 0, 0}, 4}
  ]

  @blocked_v6 [
    # IPv4-IPv6 translation (NAT64), well-known and local-use prefixes
    {{0x64, 0xFF9B, 0, 0, 0, 0, 0, 0}, 96},
    {{0x64, 0xFF9B, 1, 0, 0, 0, 0, 0}, 48},
    # Discard-only
    {{0x100, 0, 0, 0, 0, 0, 0, 0}, 64},
    # IETF protocol assignments: Teredo 2001::/32, benchmarking 2001:2::/48,
    # ORCHID 2001:10::/28, ORCHIDv2 2001:20::/28 and the rest of the block
    {{0x2001, 0, 0, 0, 0, 0, 0, 0}, 23},
    # Documentation
    {{0x2001, 0x0DB8, 0, 0, 0, 0, 0, 0}, 32},
    # 6to4: carries an IPv4 address and is relayed; refused outright
    {{0x2002, 0, 0, 0, 0, 0, 0, 0}, 16},
    # Documentation
    {{0x3FFF, 0, 0, 0, 0, 0, 0, 0}, 20},
    # Unique local
    {{0xFC00, 0, 0, 0, 0, 0, 0, 0}, 7},
    # Link-local
    {{0xFE80, 0, 0, 0, 0, 0, 0, 0}, 10},
    # Multicast
    {{0xFF00, 0, 0, 0, 0, 0, 0, 0}, 8}
  ]

  @doc """
  Checks an endpoint and resolves its host: `{:ok, %Endpoint{}}` with the
  address to connect to, or `{:error, reason}`: `:invalid` (not an https
  address), `:unresolved` (its host has no address) or `:private_address`.
  """
  def check(endpoint) when is_binary(endpoint) do
    with {:ok, uri} <- parse(endpoint),
         {:ok, ips} <- resolve(uri.host),
         :ok <- all_allowed(ips, uri.scheme) do
      {:ok,
       %__MODULE__{
         scheme: uri.scheme,
         host: String.downcase(uri.host),
         port: uri.port,
         path: (uri.path || "/") <> if(uri.query, do: "?" <> uri.query, else: ""),
         ip: hd(ips)
       }}
    end
  end

  def check(_endpoint), do: {:error, :invalid}

  @doc """
  The origin of an endpoint, as a VAPID token's audience names it: the
  scheme and host in lower case, an IPv6 host in brackets, and the port
  only when it is not the scheme's default. `https://[::1]:8443`.
  """
  def origin(endpoint) when is_binary(endpoint) do
    %URI{scheme: scheme, host: host, port: port} = URI.parse(endpoint)
    String.downcase(scheme) <> "://" <> authority(String.downcase(scheme), host, port)
  end

  @doc "Host and port as a `Host` header carries them: `[::1]:8443`, `push.example.net`."
  def authority(scheme, host, port) do
    host = String.downcase(host)
    host = if String.contains?(host, ":"), do: "[#{host}]", else: host
    default? = (scheme == "https" and port == 443) or (scheme == "http" and port == 80)
    if default?, do: host, else: "#{host}:#{port}"
  end

  defp parse(endpoint) do
    with true <- String.valid?(endpoint) and not String.contains?(endpoint, [" ", "\\"]),
         {:ok, %URI{scheme: scheme, host: host, userinfo: nil} = uri}
         when is_binary(host) and host != "" <- URI.new(endpoint),
         true <- scheme == "https" or (scheme == "http" and loopback_allowed?()) do
      {:ok, uri}
    else
      _ -> {:error, :invalid}
    end
  end

  defp resolve(host) do
    literal = host |> String.trim_leading("[") |> String.trim_trailing("]")

    case :inet.parse_strict_address(String.to_charlist(literal)) do
      {:ok, ip} -> {:ok, [ip]}
      {:error, _} -> resolve_name(host)
    end
  end

  defp resolve_name(host) do
    resolver = Keyword.get(config(), :resolver, &system_resolve/1)

    case resolver.(host) do
      [_ | _] = ips -> {:ok, ips}
      _ -> {:error, :unresolved}
    end
  end

  defp system_resolve(host) do
    name = String.to_charlist(host)

    for family <- [:inet, :inet6],
        {:ok, ips} <- [:inet.getaddrs(name, family)],
        ip <- ips,
        do: ip
  end

  # Every address must be allowed, not only the first: a name that also
  # resolves inside is refused whichever address a later lookup would pick.
  defp all_allowed(ips, scheme) do
    cond do
      Enum.all?(ips, &public?/1) and scheme == "https" -> :ok
      loopback_allowed?() and Enum.all?(ips, &loopback?/1) -> :ok
      true -> {:error, :private_address}
    end
  end

  @doc "True for an address on the public internet: in no blocked range."
  def public?({_, _, _, _} = ip),
    do: valid?(ip, 255) and not Enum.any?(@blocked_v4, &in_range?(ip, &1, 8))

  # An IPv4 address mapped into IPv6 (::ffff:a.b.c.d) is judged as itself;
  # anything else must be global unicast (2000::/3) and in no blocked range.
  def public?({0, 0, 0, 0, 0, 0xFFFF, g, h}),
    do: public?({g >>> 8, g &&& 0xFF, h >>> 8, h &&& 0xFF})

  def public?({a, _, _, _, _, _, _, _} = ip) do
    valid?(ip, 0xFFFF) and (a &&& 0xE000) == 0x2000 and
      not Enum.any?(@blocked_v6, &in_range?(ip, &1, 16))
  end

  def public?(_ip), do: false

  defp valid?(ip, max), do: ip |> Tuple.to_list() |> Enum.all?(&(is_integer(&1) and &1 in 0..max))

  defp in_range?(ip, {base, bits}, width) do
    size = tuple_size(ip) * width
    shift = size - bits
    to_integer(ip, width) >>> shift == to_integer(base, width) >>> shift
  end

  defp to_integer(ip, width),
    do: ip |> Tuple.to_list() |> Enum.reduce(0, fn part, acc -> (acc <<< width) + part end)

  defp loopback?({127, _, _, _}), do: true
  defp loopback?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  defp loopback?(_ip), do: false

  defp loopback_allowed?, do: Keyword.get(config(), :allow_loopback, false)

  defp config, do: Application.get_env(:techat, Techat.Push, [])
end
