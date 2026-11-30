defmodule TechatWeb.Origins do
  @moduledoc """
  Which browser origins may use the live socket and `/mcp`: one rule for
  both. An origin is allowed when its scheme, host and port all match the
  public address (`TechatWeb.Endpoint.url/0`, from `PHX_HOST`,
  `PHX_SCHEME` and `PORT`) or an origin in `TECHAT_ALLOWED_ORIGINS`.

  When the public host is this machine itself (`localhost`, `127.0.0.1`
  or `::1`), the other loopback spellings on the same scheme and port are
  allowed too, so a page opened at `http://127.0.0.1:4000` goes live on an
  install whose address is `http://localhost:4000`. No other host is.
  """

  @loopback ["localhost", "127.0.0.1", "::1"]

  @doc """
  True when `origin` (a `%URI{}`, as Phoenix's socket passes it, or the
  text of an `Origin` header) is allowed for the running endpoint. Used as
  the socket's `check_origin` (`{TechatWeb.Origins, :allowed?, []}`).
  """
  def allowed?(origin) do
    allowed?(
      origin,
      TechatWeb.Endpoint.struct_url(),
      Application.get_env(:techat, :allowed_origins, [])
    )
  end

  @doc """
  The rule itself: `origin` against the public address `public` (a
  `%URI{}`) and the extra origins `extra` (texts).
  """
  def allowed?(origin, public, extra) when is_binary(origin) do
    case URI.new(origin) do
      {:ok, uri} -> allowed?(uri, public, extra)
      {:error, _} -> false
    end
  end

  def allowed?(%URI{scheme: scheme, host: host} = uri, %URI{} = public, extra)
      when scheme in ["http", "https"] and is_binary(host) and host != "" do
    own = key(public)

    extra =
      Enum.flat_map(extra, fn text ->
        case URI.new(text) do
          {:ok, %URI{host: host} = uri} when is_binary(host) -> [key(uri)]
          _ -> []
        end
      end)

    key(uri) in ([own | loopback_spellings(own)] ++ extra)
  end

  def allowed?(_origin, _public, _extra), do: false

  @doc "The public host as written in an address: an IPv6 one in brackets."
  def public_host do
    host = TechatWeb.Endpoint.struct_url().host
    if String.contains?(host, ":"), do: "[#{host}]", else: host
  end

  defp loopback_spellings({scheme, host, port}) do
    if host in @loopback,
      do: for(other <- @loopback, other != host, do: {scheme, other, port}),
      else: []
  end

  # URI.new/1 keeps "[::1]" as "::1" and fills in the scheme's default port.
  defp key(%URI{scheme: scheme, host: host, port: port}) do
    scheme = String.downcase(scheme || "")
    {scheme, String.downcase(host || ""), port || URI.default_port(scheme)}
  end
end
