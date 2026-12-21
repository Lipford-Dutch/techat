defmodule TechatWeb.DesktopNotificationsController do
  @moduledoc """
  `GET /desktop/notifications?after=<cursor>`: what the desktop app shows
  as notifications, and the unread total for its badge
  (`Techat.Push.DesktopFeed`, docs/DESKTOP.md). Only the page techat
  serves inside the desktop app asks, every few seconds, with the person's
  ordinary session cookie: there is no token for it.

  JSON only, never cached. It answers nothing to anyone else:

  - a request from another site is refused with 403. A browser sends no
    `Origin` on a same-origin `GET`, so the page sends the header
    `x-techat-desktop: 1`, which another site cannot send without a CORS
    preflight this install never answers; an `Origin`, when there is one,
    must be this install's own (`TechatWeb.Origins`), as for
    `POST /push/renew`, and a `Sec-Fetch-Site`, when there is one, must
    say `same-origin`;
  - signed out, deactivated or an agent: 401 and an empty body;
  - more than 30 asks in 60 seconds from one session: 429.
  """
  use TechatWeb, :controller

  alias Techat.Accounts
  alias Techat.Chat.ActionLimiter
  alias Techat.Push.DesktopFeed

  def index(conn, params) do
    with :ok <- same_site(conn),
         {:ok, session_id} <- session_id(conn),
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

  # The limit is per session: the row the cookie names.
  defp session_id(conn) do
    with %{} <- conn.assigns.current_scope,
         token when is_binary(token) <- get_session(conn, :member_token),
         {_member, session} <- Accounts.get_member_by_session_token(token) do
      {:ok, session.id}
    else
      _ -> :error
    end
  end

  defp cursor(%{"after" => value}) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} when n >= 0 -> n
      _ -> nil
    end
  end

  defp cursor(_params), do: nil
end
