defmodule TechatWeb.PushController do
  @moduledoc """
  `POST /push/renew`: the service worker's `pushsubscriptionchange` sends
  the subscription the browser renewed a device with, and the device row is
  swapped (`Techat.Push.renew_device/3`), so notifications do not stop
  silently when a browser renews its subscription.

  A service worker holds no CSRF token, so this route has none: the session
  cookie names the member (it is `SameSite=Lax`, never sent on another
  site's POST), the request must carry this install's own `Origin`, and its
  body is JSON, which another site cannot send without asking first. It
  only ever changes a device of the member signed in.
  """
  use TechatWeb, :controller

  alias Techat.Push

  def renew(conn, params) do
    scope = conn.assigns.current_scope
    token = get_session(conn, :member_token)

    cond do
      not same_origin?(conn) ->
        send_resp(conn, 403, "")

      is_nil(scope) ->
        send_resp(conn, 404, "")

      true ->
        case Push.renew_device(scope, token, params) do
          {:ok, _device} -> send_resp(conn, 204, "")
          {:error, :not_found} -> send_resp(conn, 404, "")
          {:error, :too_fast} -> send_resp(conn, 429, "")
          {:error, _reason} -> send_resp(conn, 400, "")
        end
    end
  end

  defp same_origin?(conn) do
    case get_req_header(conn, "origin") do
      [origin] -> TechatWeb.Origins.allowed?(origin)
      _ -> false
    end
  end
end
