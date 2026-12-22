defmodule TechatWeb.DesktopNotificationsController do
  @moduledoc """
  `GET /desktop/notifications?after=<cursor>`: what the desktop app shows
  as notifications (`Techat.Push.DesktopFeed`, docs/DESKTOP.md). The
  unread total for its badge is not here: the page hands it to the app.
  Only the page techat serves inside the desktop app asks, every few
  seconds, with the person's ordinary session cookie: there is no token
  for it.

  JSON or an empty status, whatever the request says it accepts, never
  cached. It answers nothing to anyone else:

  - a request from another site is refused with 403. A browser sends no
    `Origin` on a same-origin `GET`, so the page sends the header
    `x-techat-desktop: 1`, which another site cannot send without a CORS
    preflight this install never answers; an `Origin`, when there is one,
    must be this install's own (`TechatWeb.Origins`), as for
    `POST /push/renew`, and a `Sec-Fetch-Site`, when there is one, must
    say `same-origin`;
  - signed out, deactivated or an agent: 401 and an empty body;
  - it reads the session without extending it or counting it as activity
    (`fetch_current_scope_for_member/2` with `background: true`): the page
    asks on a timer, not the person;
  - a cursor that is not a message id (out of range, not digits) is no
    cursor: the answer starts from now;
  - more than 30 asks in 60 seconds from one session: 429.
  """
  use TechatWeb, :controller

  alias Techat.Chat.ActionLimiter
  alias Techat.Push.DesktopFeed

  def index(conn, params) do
    with :ok <- same_site(conn),
         session_id when is_integer(session_id) <- conn.assigns[:current_session_id],
         :ok <- ActionLimiter.hit(:desktop, session_id),
         {:ok, feed} <- DesktopFeed.since(conn.assigns.current_scope, cursor(params)) do
      json(conn, feed)
    else
      :forbidden -> send_resp(conn, 403, "")
      {:error, :too_fast} -> send_resp(conn, 429, "")
      _ -> send_resp(conn, 401, "")
    end
  end

  defp same_site(conn) do
    marked? = get_req_header(conn, "x-techat-desktop") == ["1"]

    origin_ok? =
      case get_req_header(conn, "origin") do
        [] -> true
        [origin] -> TechatWeb.Origins.allowed?(origin)
        _ -> false
      end

    fetch_ok? = get_req_header(conn, "sec-fetch-site") in [[], ["same-origin"]]

    if marked? and origin_ok? and fetch_ok?, do: :ok, else: :forbidden
  end

  # A message id as `Techat.Accounts.parse_id/1` reads one, or 0 for an
  # empty install; anything else (out of range, not digits) is no cursor,
  # and the answer starts from now.
  defp cursor(%{"after" => "0"}), do: 0

  defp cursor(%{"after" => value}) do
    case Techat.Accounts.parse_id(value) do
      {:ok, id} -> id
      _ -> nil
    end
  end

  defp cursor(_params), do: nil
end
