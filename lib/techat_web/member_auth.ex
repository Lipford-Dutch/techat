defmodule TechatWeb.MemberAuth do
  @moduledoc """
  Sessions in the browser: the plugs and LiveView hooks that find the signed-in
  member, send a fresh install to `/setup`, require a member or the owner, and
  sign in and out.
  """
  use TechatWeb, :verified_routes

  import Plug.Conn
  import Phoenix.Controller

  alias Techat.Accounts
  alias Techat.Accounts.{Admin, Scope}

  # A session in use is marked used at most once a day; that mark is what
  # keeps it alive for another 30 days.
  @touch_after_seconds 24 * 60 * 60

  @doc "Starts a new session for the member and sends them on."
  def sign_in_member(conn, member) do
    user_agent = conn |> get_req_header("user-agent") |> List.first()
    token = Accounts.generate_session_token(member, user_agent)
    return_to = get_session(conn, :member_return_to)

    conn
    |> renew_session()
    |> put_token_in_session(token)
    |> redirect(to: return_to || ~p"/")
  end

  @doc """
  Ends the session and disconnects its LiveViews. The session's push device
  goes with it; `endpoint`, the push subscription the page had, removes a
  device of this member saved before devices had a session.
  """
  def sign_out_member(conn, endpoint \\ nil) do
    if token = get_session(conn, :member_token) do
      Accounts.sign_out(token, endpoint)
      Accounts.disconnect([token])
    end

    conn
    |> renew_session()
    |> redirect(to: ~p"/sign-in")
  end

  # Renews the session id and clears it, against session fixation.
  defp renew_session(conn) do
    delete_csrf_token()

    conn
    |> configure_session(renew: true)
    |> clear_session()
  end

  defp put_token_in_session(conn, token) do
    conn
    |> put_session(:member_token, token)
    |> put_session(:live_socket_id, Accounts.session_topic(token))
  end

  @doc """
  Plug: assigns `current_scope` from the session, nil member when signed
  out, and `current_session_id`, the session's row.

  A request a person makes keeps their session alive and says they were
  active. With `background: true`, for what a page asks by itself on a
  timer (the desktop app's notifications), it only reads the session: it
  neither extends it nor sends the cookie again nor counts as activity, so
  a window left open on an unattended computer still signs out in time.
  """
  def fetch_current_scope_for_member(conn, opts) do
    background? = Keyword.get(List.wrap(opts), :background, false)

    with token when is_binary(token) <- get_session(conn, :member_token),
         {member, session} <- Accounts.get_member_by_session_token(token) do
      conn =
        conn
        |> assign(:current_scope, Scope.for_member(member))
        |> assign(:current_session_id, session.id)

      if background? do
        conn
      else
        Accounts.note_session_active(
          session,
          conn |> get_req_header("user-agent") |> List.first()
        )

        maybe_touch_session(conn, token, session.used_at)
      end
    else
      _ -> conn |> assign(:current_scope, nil) |> assign(:current_session_id, nil)
    end
  end

  defp maybe_touch_session(conn, token, used_at) do
    if DateTime.diff(DateTime.utc_now(), used_at) >= @touch_after_seconds do
      Accounts.touch_session_token(token)
      # Writing the session again sends the cookie again, with a fresh max age.
      put_session(conn, :member_token, token)
    else
      conn
    end
  end

  @doc "Plug: on an install with no members, every page goes to `/setup`."
  def redirect_to_setup_if_needed(conn, _opts) do
    if conn.request_path != "/setup" and Accounts.setup_needed?() do
      conn |> redirect(to: ~p"/setup") |> halt()
    else
      conn
    end
  end

  @doc """
  The session `/setup` mounts with: whether no setup code is asked, and
  the client address, which counts guesses at the code. No code is asked
  only when whoever started the server opted in (`TECHAT_LOCAL_SETUP=true`,
  as the desktop app and development do) and the request came from this
  machine (`TechatWeb.RemoteIp.local?/1`). Read from the first HTTP request
  and signed into the page, so the socket cannot change it.
  """
  def setup_session(conn) do
    %{
      "setup_local" =>
        Application.get_env(:techat, :local_setup, false) == true and
          TechatWeb.RemoteIp.local?(conn),
      "setup_address" => conn.remote_ip |> :inet.ntoa() |> to_string()
    }
  end

  @doc "Plug: pages for signed-in members are never stored by the browser or a proxy."
  def no_store(conn, _opts), do: put_resp_header(conn, "cache-control", "no-store")

  @doc "Plug: sends a signed-out visitor to sign in, remembering where they were going."
  def require_authenticated_member(conn, _opts) do
    if conn.assigns.current_scope do
      conn
    else
      conn
      |> maybe_store_return_to()
      |> redirect(to: ~p"/sign-in")
      |> halt()
    end
  end

  @doc "Plug: sends a signed-in member away from sign-in and the like."
  def redirect_if_member_is_authenticated(conn, _opts) do
    if conn.assigns.current_scope do
      conn |> redirect(to: ~p"/") |> halt()
    else
      conn
    end
  end

  defp maybe_store_return_to(%{method: "GET"} = conn) do
    put_session(conn, :member_return_to, current_path(conn))
  end

  defp maybe_store_return_to(conn), do: conn

  @doc """
  LiveView hooks:

    * `:require_authenticated` - assigns `current_scope` and `session_token`,
      or sends the visitor to sign in. A guest gets 404 on the pages a guest
      may not open (Agents, Work, Browse rooms, New room). A connected page listens on its
      member's access topic (`Techat.Accounts.Admin.access_topic/1`) and
      goes to sign-in when its session ended or its member was deactivated,
      by this server or by `techatctl` (`Techat.Accounts.AccessWatch`).
    * `:require_owner` - also requires an active owner; anyone else gets 404.
      The page closes when its member stops being an owner, and every event
      on it checks that first.
    * `:redirect_if_authenticated` - for sign-in and the like.
    * `:require_setup` - `/setup` answers 404 once any member exists.
  """
  def on_mount(:require_authenticated, _params, session, socket) do
    socket = mount_current_scope(socket, session)

    cond do
      is_nil(socket.assigns.current_scope) ->
        {:halt, Phoenix.LiveView.redirect(socket, to: sign_in_or_setup())}

      guest_hidden?(socket) ->
        raise TechatWeb.NotFoundError

      Phoenix.LiveView.connected?(socket) ->
        member_id = socket.assigns.current_scope.member.id
        Phoenix.PubSub.subscribe(Techat.PubSub, Admin.access_topic(member_id))

        {:cont,
         Phoenix.LiveView.attach_hook(socket, :access_changed, :handle_info, &access_changed/2)}

      true ->
        {:cont, socket}
    end
  end

  def on_mount(:require_owner, _params, _session, socket) do
    if Admin.owner?(socket.assigns.current_scope) do
      {:cont,
       socket
       |> Phoenix.Component.assign(:owner_page?, true)
       |> Phoenix.LiveView.attach_hook(:owner_events, :handle_event, &owner_event/3)}
    else
      raise TechatWeb.NotFoundError
    end
  end

  def on_mount(:redirect_if_authenticated, _params, session, socket) do
    socket = mount_current_scope(socket, session)

    cond do
      socket.assigns.current_scope -> {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/")}
      Accounts.setup_needed?() -> {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/setup")}
      true -> {:cont, socket}
    end
  end

  def on_mount(:require_setup, _params, _session, socket) do
    if Accounts.setup_needed?(), do: {:cont, socket}, else: raise(TechatWeb.NotFoundError)
  end

  # Pages a guest may not open: they answer 404, by link or by hand-typed
  # address. Members and Connections are owner pages already.
  @guest_hidden [
    TechatWeb.AgentsLive,
    TechatWeb.TokensLive,
    TechatWeb.WorkLive,
    TechatWeb.BrowseRoomsLive,
    TechatWeb.NewRoomLive
  ]

  defp guest_hidden?(socket) do
    socket.view in @guest_hidden and Techat.Chat.Access.guest?(socket.assigns.current_scope)
  end

  # What the member may do changed: recheck it, as the database has it now.
  # The page keeps the member as they are now (a new role shows at once);
  # a guest's page for what a guest may not see closes, as does a room page
  # for a room they may no longer read.
  defp access_changed(:access_changed, socket) do
    case Accounts.get_member_by_session_token(socket.assigns.session_token) do
      nil ->
        {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/sign-in")}

      {member, _used_at} ->
        socket =
          Phoenix.Component.assign(socket, :current_scope, %{
            socket.assigns.current_scope
            | member: member
          })

        cond do
          socket.assigns[:owner_page?] == true and not Admin.owner?(socket.assigns.current_scope) ->
            {:halt, no_longer_owner(socket)}

          guest_hidden?(socket) ->
            {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/")}

          match?(%Techat.Chat.Room{}, socket.assigns[:room]) and
              not Techat.Chat.can_read?(socket.assigns.current_scope, socket.assigns.room) ->
            {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/")}

          true ->
            {:halt, socket}
        end
    end
  end

  defp access_changed(_message, socket), do: {:cont, socket}

  # Every event on an owner page is for an active owner only; a page left
  # open after its member stopped being one closes instead.
  defp owner_event(_event, _params, socket) do
    if Admin.owner?(socket.assigns.current_scope),
      do: {:cont, socket},
      else: {:halt, no_longer_owner(socket)}
  end

  defp no_longer_owner(socket) do
    socket
    |> Phoenix.LiveView.put_flash(:info, "You are no longer an owner.")
    |> Phoenix.LiveView.redirect(to: ~p"/")
  end

  defp sign_in_or_setup do
    if Accounts.setup_needed?(), do: ~p"/setup", else: ~p"/sign-in"
  end

  defp mount_current_scope(socket, session) do
    socket
    |> Phoenix.Component.assign_new(:session_token, fn -> session["member_token"] end)
    |> Phoenix.Component.assign_new(:current_scope, fn ->
      case Accounts.get_member_by_session_token(session["member_token"]) do
        {member, member_session} ->
          # A page reached by live navigation makes no request of its own.
          if Phoenix.LiveView.connected?(socket),
            do: Accounts.note_session_active(member_session)

          Scope.for_member(member)

        nil ->
          nil
      end
    end)
  end
end
