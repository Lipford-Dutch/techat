defmodule TechatWeb.PushController do
  @moduledoc """
  `POST /push/renew`: the service worker's `pushsubscriptionchange` sends
  the subscription the browser renewed a device with, and the device row is
  swapped (`Techat.Push.renew_device/3`), so notifications do not stop
  silently when a browser renews its subscription.

  A service worker holds no CSRF token, so this route has none. Instead:
  the session cookie names the member (it is `SameSite=Lax`, never sent on
  another site's POST); the request must carry an `Origin` that is this
  install's own address (`TechatWeb.Origins`: the public address, its
  loopback spellings, or one in `TECHAT_ALLOWED_ORIGINS`); and its body
  must be `application/json`, which another site cannot send without a
  preflight. A form, `text/plain` or any other body is refused with 415
  before it is read (`TechatWeb.Api.Parsers`). It only ever changes a
  device of the member signed in: a new endpoint that is already another
  member's device is refused with 409, and that device is left alone.

  `POST /push/adopt`: a signed-in page sends the subscription its browser
  holds, once per tab, and a device of this member saved before devices
  belonged to a session, with that endpoint and the same keys, is tied to
  this session (`Techat.Push.adopt_device/3`). The same checks as renew;
  it answers 204 whether or not a device was adopted.
  """
  use TechatWeb, :controller

  alias Techat.Push

  def renew(conn, params) do
    scope = conn.assigns.current_scope
    token = get_session(conn, :member_token)

    cond do
      not json?(conn) ->
        send_resp(conn, 415, "")

      not same_origin?(conn) ->
        send_resp(conn, 403, "")

      is_nil(scope) ->
        send_resp(conn, 404, "")

      true ->
        case Push.renew_device(scope, token, params) do
          {:ok, _device} -> send_resp(conn, 204, "")
          {:error, :not_found} -> send_resp(conn, 404, "")
          {:error, :too_fast} -> send_resp(conn, 429, "")
          {:error, :endpoint_taken} -> send_resp(conn, 409, "")
          {:error, _reason} -> send_resp(conn, 400, "")
        end
    end
  end

  def adopt(conn, params) do
    scope = conn.assigns.current_scope
    token = get_session(conn, :member_token)

    cond do
      not json?(conn) ->
        send_resp(conn, 415, "")

      not same_origin?(conn) ->
        send_resp(conn, 403, "")

      is_nil(scope) ->
        send_resp(conn, 404, "")

      true ->
        case Push.adopt_device(scope, token, params) do
          {:ok, _count} -> send_resp(conn, 204, "")
          {:error, :not_found} -> send_resp(conn, 404, "")
          {:error, _reason} -> send_resp(conn, 400, "")
        end
    end
  end

  @doc "True when the request says its body is JSON, and nothing else."
  def json?(conn) do
    case get_req_header(conn, "content-type") do
      [type] ->
        case Plug.Conn.Utils.content_type(type) do
          {:ok, "application", "json", _params} -> true
          _ -> false
        end

      _ ->
        false
    end
  end

  defp same_origin?(conn) do
    case get_req_header(conn, "origin") do
      [origin] -> TechatWeb.Origins.allowed?(origin)
      _ -> false
    end
  end
end
