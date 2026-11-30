defmodule Techat.Push.Endpoint do
  @moduledoc """
  Which push service addresses techat will contact. An endpoint must be
  `https`, and its host must resolve only to public addresses: never a
  private, loopback, link-local, shared, multicast or reserved one, so a
  subscription cannot make the server call inside the network it runs in.
  The check runs when a subscription is saved and again before each send,
  and the send connects to the address that was checked.

  Tests open the rule to `http` on loopback for a fake push service
  (`allow_loopback: true` under `Techat.Push` in the config), and may name a
  resolver (`resolver:`, a function from a host to a list of addresses).
  """

  import Bitwise

  defstruct [:scheme, :host, :port, :path, :ip]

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
         host: uri.host,
         port: uri.port,
         path: (uri.path || "/") <> if(uri.query, do: "?" <> uri.query, else: ""),
         ip: hd(ips)
       }}
    end
  end

  def check(_endpoint), do: {:error, :invalid}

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
    case :inet.parse_strict_address(
           String.to_charlist(String.trim(host, "[") |> String.trim("]"))
         ) do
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

  @doc "True for an address on the public internet."
  def public?({a, b, _c, _d} = ip) when tuple_size(ip) == 4 do
    not (a == 0 or a == 10 or a == 127 or a >= 224 or
           (a == 100 and b in 64..127) or
           (a == 169 and b == 254) or
           (a == 172 and b in 16..31) or
           (a == 192 and b == 168) or
           (a == 192 and b == 0 and elem(ip, 2) in [0, 2]) or
           (a == 198 and b in 18..19) or
           (a == 198 and b == 51 and elem(ip, 2) == 100) or
           (a == 203 and b == 0 and elem(ip, 2) == 113))
  end

  def public?({a, b, c, d, e, f, g, h}) do
    cond do
      # :: and ::1, and IPv4 written inside IPv6 (mapped, compatible,
      # translated): judged as the IPv4 address they carry.
      a == 0 and b == 0 and c == 0 and d == 0 and e == 0 and f in [0, 0xFFFF] ->
        public?({g >>> 8, g &&& 0xFF, h >>> 8, h &&& 0xFF})

      a == 0x64 and b == 0xFF9B ->
        false

      # Unique local fc00::/7, link-local fe80::/10, multicast ff00::/8,
      # documentation 2001:db8::/32, and everything outside 2000::/3.
      (a &&& 0xFE00) == 0xFC00 or (a &&& 0xFFC0) == 0xFE80 or (a &&& 0xFF00) == 0xFF00 ->
        false

      a == 0x2001 and b == 0x0DB8 ->
        false

      true ->
        (a &&& 0xE000) == 0x2000
    end
  end

  def public?(_ip), do: false

  defp loopback?({127, _, _, _}), do: true
  defp loopback?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  defp loopback?(_ip), do: false

  defp loopback_allowed?, do: Keyword.get(config(), :allow_loopback, false)

  defp config, do: Application.get_env(:techat, Techat.Push, [])
end
