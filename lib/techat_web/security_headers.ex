defmodule TechatWeb.SecurityHeaders do
  @moduledoc """
  The response headers that keep pages to their own origin: the
  Content-Security-Policy for the app's pages, and HSTS when the public
  address is `https` (`config/runtime.exs` sets `:hsts`).
  """
  import Plug.Conn

  @doc """
  Pages load scripts, styles, fonts and images from this origin only, and
  connect back to it only (the LiveView socket included). `data:` images are
  the theme's own icons in CSS; `blob:` images are the previews of files a
  member is about to upload. Nothing may frame a page.
  """
  def content_security_policy(conn, _opts) do
    put_resp_header(conn, "content-security-policy", policy())
  end

  @doc "Tells browsers to use HTTPS only, when the public address is https."
  def hsts(conn, _opts) do
    if Application.get_env(:techat, :hsts, false),
      do: put_resp_header(conn, "strict-transport-security", "max-age=31536000"),
      else: conn
  end

  @doc "The policy text."
  def policy do
    %URI{host: host} = TechatWeb.Endpoint.struct_url()

    Enum.join(
      [
        "default-src 'self'",
        "script-src 'self'",
        "style-src 'self'",
        "img-src 'self' data: blob:",
        "font-src 'self'",
        # 'self' covers the socket in current browsers; the ws and wss
        # addresses are named too for those that read 'self' as http only.
        "connect-src 'self' ws://#{host}:* wss://#{host}:*",
        "manifest-src 'self'",
        "worker-src 'self'",
        "object-src 'none'",
        "base-uri 'self'",
        "form-action 'self'",
        "frame-ancestors 'none'"
      ],
      "; "
    )
  end
end
