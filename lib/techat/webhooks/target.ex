defmodule Techat.Webhooks.Target do
  @moduledoc """
  Which addresses an outbound webhook may be sent to. By default a webhook
  URL must be `https` and its host must resolve only to public addresses
  (`Techat.Push.Endpoint.public?/1`), so a webhook cannot make the server
  call inside the network it runs in. An owner may allow private addresses
  for one webhook (`allow_private`), for a sibling app on the LAN, the same
  machine or a Tailscale network: then `http` is allowed too, and every
  address except the link-local ranges (where most cloud metadata services
  live), the metadata services outside them (`private_ok?/1`),
  unspecified, multicast and broadcast addresses.

  The check runs when a webhook is saved and again before each send, and
  the send connects to the address that was checked, so a name cannot
  resolve to one address for the check and another for the send. Tests may
  name a resolver under `Techat.Webhooks` in the config (`resolver:`).
  """

  alias Techat.Push.Endpoint

  defstruct [:scheme, :host, :port, :path, :ip]

  @doc """
  `{:ok, %Target{}}` with the address to connect to, or `{:error, reason}`:
  `:invalid` (not an http(s) URL, or http without `allow_private`),
  `:unresolved`, `:private_address` (allowed with `allow_private`) or
  `:blocked_address` (never allowed, so nothing should suggest it could be).
  """
  def check(url, allow_private) when is_binary(url) do
    with {:ok, uri} <- parse(url),
         resolved = resolve(uri.host),
         :ok <- none_blocked(resolved),
         :ok <- scheme_allowed(uri.scheme, allow_private),
         {:ok, ips} <- resolved,
         :ok <- all_allowed(ips, allow_private) do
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

  def check(_url, _allow_private), do: {:error, :invalid}

  @doc "A sentence for a refusal, for the admin page."
  def refusal(:invalid), do: "Use an https address (or http with private addresses allowed)."
  def refusal(:unresolved), do: "That host has no address. Check the URL."

  def refusal(:private_address),
    do: "That address is inside a private network. Allow private addresses to send there."

  def refusal(:blocked_address),
    do: "techat never sends to that address. Check the URL."

  def refusal(_), do: "That address cannot be used."

  defp parse(url) do
    with true <- String.valid?(url) and byte_size(url) <= 2000,
         true <- not String.contains?(url, [" ", "\\", "\n", "\r"]),
         {:ok, %URI{scheme: scheme, host: host, userinfo: nil} = uri}
         when is_binary(host) and host != "" <- URI.new(url),
         true <- scheme in ["https", "http"] do
      {:ok, uri}
    else
      _ -> {:error, :invalid}
    end
  end

  defp scheme_allowed("https", _allow_private), do: :ok
  defp scheme_allowed("http", true), do: :ok
  defp scheme_allowed(_scheme, _allow_private), do: {:error, :invalid}

  defp resolve(host) do
    literal = host |> String.trim_leading("[") |> String.trim_trailing("]")

    case :inet.parse_strict_address(String.to_charlist(literal)) do
      {:ok, ip} ->
        {:ok, [ip]}

      {:error, _} ->
        resolver = Keyword.get(config(), :resolver, &system_resolve/1)

        case resolver.(host) do
          [_ | _] = ips -> {:ok, ips}
          _ -> {:error, :unresolved}
        end
    end
  end

  defp system_resolve(host) do
    name = String.to_charlist(host)

    for family <- [:inet, :inet6],
        {:ok, ips} <- [:inet.getaddrs(name, family)],
        ip <- ips,
        do: ip
  end

  # Before the scheme, so an http address that is never allowed is not told
  # to allow private addresses.
  defp none_blocked({:ok, ips}),
    do: if(Enum.all?(ips, &private_ok?/1), do: :ok, else: {:error, :blocked_address})

  defp none_blocked(_unresolved), do: :ok

  defp all_allowed(_ips, true), do: :ok

  defp all_allowed(ips, _),
    do: if(Enum.all?(ips, &Endpoint.public?/1), do: :ok, else: {:error, :private_address})

  @doc """
  True for an address a webhook with private addresses allowed may reach:
  any but cloud metadata services, unspecified, link-local, multicast and
  broadcast or reserved. An IPv6 address that carries an IPv4 one (mapped,
  IPv4-compatible, NAT64, 6to4 or Teredo) is judged by the one it carries.
  """
  # Metadata services outside link-local: Alibaba Cloud, Azure's host
  # agent, Oracle Cloud; below, AWS (fd00:ec2::/32) and Google Cloud.
  def private_ok?({100, 100, 100, 200}), do: false
  def private_ok?({168, 63, 129, 16}), do: false
  def private_ok?({192, 0, 0, 192}), do: false
  def private_ok?({0, _, _, _}), do: false
  def private_ok?({169, 254, _, _}), do: false
  def private_ok?({a, _, _, _}) when a >= 224, do: false
  def private_ok?({_, _, _, _} = ip), do: valid?(ip, 255)
  def private_ok?({0, 0, 0, 0, 0, 0, 0, 0}), do: false

  def private_ok?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  def private_ok?({0, 0, 0, 0, 0, 0, g, h}), do: private_ok?(ipv4(g, h))
  def private_ok?({0, 0, 0, 0, 0, 0xFFFF, g, h}), do: private_ok?(ipv4(g, h))
  # NAT64: the well-known prefix, then the local-use one.
  def private_ok?({0x64, 0xFF9B, 0, 0, 0, 0, g, h}), do: private_ok?(ipv4(g, h))
  def private_ok?({0x64, 0xFF9B, 1, _, _, _, g, h}), do: private_ok?(ipv4(g, h))
  # 6to4, then Teredo: the server's address and the client's, inverted.
  def private_ok?({0x2002, b, c, _, _, _, _, _}), do: private_ok?(ipv4(b, c))

  def private_ok?({0x2001, 0, c, d, _, _, g, h}),
    do:
      private_ok?(ipv4(c, d)) and
        private_ok?(ipv4(Bitwise.bxor(g, 0xFFFF), Bitwise.bxor(h, 0xFFFF)))

  def private_ok?({0xFD00, 0xEC2, _, _, _, _, _, _}), do: false
  def private_ok?({0xFD20, 0xCE, 0, 0, 0, 0, 0, 0x254}), do: false
  def private_ok?({a, _, _, _, _, _, _, _}) when a >= 0xFE80 and a <= 0xFEBF, do: false
  def private_ok?({a, _, _, _, _, _, _, _}) when a >= 0xFF00, do: false
  def private_ok?({_, _, _, _, _, _, _, _} = ip), do: valid?(ip, 0xFFFF)
  def private_ok?(_), do: false

  # The IPv4 address in two 16-bit parts of an IPv6 one.
  defp ipv4(high, low),
    do:
      {Bitwise.bsr(high, 8), Bitwise.band(high, 0xFF), Bitwise.bsr(low, 8),
       Bitwise.band(low, 0xFF)}

  defp valid?(ip, max), do: ip |> Tuple.to_list() |> Enum.all?(&(is_integer(&1) and &1 in 0..max))

  defp config, do: Application.get_env(:techat, Techat.Webhooks, [])
end
