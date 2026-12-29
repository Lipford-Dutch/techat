defmodule TechatWeb.Router do
  use TechatWeb, :router

  import TechatWeb.MemberAuth
  import TechatWeb.Api.AdminController, only: [require_admin: 2]
  import TechatWeb.Api.AgentAuth
  import TechatWeb.Api.ConnectorAuth
  import TechatWeb.SecurityHeaders, only: [content_security_policy: 2]

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {TechatWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :content_security_policy
    plug :no_store
    plug :redirect_to_setup_if_needed
    plug :fetch_current_scope_for_member
  end

  # Stored files: the session finds the member; the controller answers 404
  # to anyone who may not have the file, signed in or not.
  pipeline :files do
    plug :fetch_session
    plug :fetch_current_scope_for_member
  end

  # The HTTP API for agents and personal access tokens: JSON only
  # (`TechatWeb.Api.Parsers` already set the format and read the body), a
  # bearer token, the member's rate limits (a request refused for its
  # scope still counts), and the scope a personal access token needs.
  # Never a session or a cookie.
  pipeline :api do
    plug :no_store
    plug :authenticate_agent
    plug :rate_limit
    plug :require_token_scope
  end

  # The owner's API calls: the same bearer token and limits, then an
  # active owner with the `admin` scope (`TechatWeb.Api.AdminController`).
  pipeline :api_admin do
    plug :no_store
    plug :authenticate_agent
    plug :rate_limit
    plug :require_admin
  end

  # Inbound room alerts from sibling apps: no session or cookie; each
  # request is signed with its hook's secret or carries its hook's token.
  pipeline :hooks do
    plug :no_store
  end

  # The connector routes (docs/CONNECTOR-API.md): a person's connector
  # token, never an agent's, and its own rate limit.
  pipeline :connector do
    plug :no_store
    plug :authenticate_connector
    plug :rate_limit_connector
  end

  # The MCP endpoint for agents: the same token and 401 as /api, and any
  # Origin must be this app's own. The controller reads the body and counts
  # the request against the token's limits once it knows what it is.
  pipeline :mcp do
    plug :no_store
    plug TechatWeb.Mcp.Origin
    plug :authenticate_agent
  end

  # Signed-in pages. `:require_authenticated_member` guards the first HTTP
  # request; the live_session hook guards the WebSocket and live navigation.
  scope "/", TechatWeb do
    get "/.well-known/lipford-dutch.json", LinkController, :discovery
    post "/api/link/v1/pair", LinkController, :pair
    get "/api/link/v1/connection", LinkController, :connection
    delete "/api/link/v1/connection", LinkController, :disconnect
    post "/api/link/v1/previews", LinkController, :previews
    get "/api/link/v1/events", LinkController, :feed
    post "/api/link/v1/events", LinkController, :push
  end

  scope "/", TechatWeb do
    pipe_through [:browser, :require_authenticated_member]

    live_session :signed_in,
      on_mount: [
        {TechatWeb.MemberAuth, :require_authenticated},
        TechatWeb.RoomsSidebar,
        TechatWeb.UpdateHook,
        TechatWeb.PresenceHook
      ] do
      live "/", HomeLive
      live "/profile", ProfileLive
      live "/agents", AgentsLive, :index
      live "/agents/:id", AgentsLive, :show
      live "/questions", QuestionsLive
      live "/work", WorkLive
      live "/mentions", MentionsLive
      live "/direct/new", NewDirectLive
      live "/rooms", BrowseRoomsLive
      live "/rooms/new", NewRoomLive
      live "/rooms/:slug", RoomLive, :show
      live "/rooms/:slug/threads/:message_id", RoomLive, :thread
      live "/threads", ThreadsLive
      live "/search", SearchLive
      live "/settings/notifications", NotificationsLive
      live "/settings/tokens", TokensLive
    end

    live_session :owner,
      on_mount: [
        {TechatWeb.MemberAuth, :require_authenticated},
        {TechatWeb.MemberAuth, :require_owner},
        TechatWeb.RoomsSidebar,
        TechatWeb.UpdateHook,
        TechatWeb.PresenceHook
      ] do
      live "/members", MembersLive
      live "/admin", AdminLive
    end
  end

  # Signed-out pages: first run, sign-in, joining by invite, password reset.
  scope "/", TechatWeb do
    pipe_through [:browser]

    live_session :setup,
      on_mount: [{TechatWeb.MemberAuth, :require_setup}],
      session: {TechatWeb.MemberAuth, :setup_session, []} do
      live "/setup", SetupLive
    end

    live_session :signed_out,
      on_mount: [{TechatWeb.MemberAuth, :redirect_if_authenticated}] do
      live "/sign-in", SignInLive
      live "/invite", InviteLive
      live "/reset-password", ResetPasswordLive
    end

    post "/sign-in", MemberSessionController, :create
    delete "/sign-out", MemberSessionController, :delete
  end

  # The service worker renews a push device, and a page ties an older one
  # to its session: the session cookie and this install's Origin, no CSRF
  # token (`TechatWeb.PushController`).
  pipeline :push_renew do
    plug :fetch_session
    plug :no_store
    plug :fetch_current_scope_for_member
  end

  scope "/", TechatWeb do
    pipe_through [:push_renew]

    post "/push/renew", PushController, :renew
    post "/push/adopt", PushController, :adopt
  end

  # The desktop app's notifications: the session cookie, read without
  # extending it or counting as activity (the page asks on a timer), JSON
  # or an empty status whatever the request accepts, never cached
  # (`TechatWeb.DesktopNotificationsController`).
  pipeline :desktop do
    plug :fetch_session
    plug :no_store
    plug :fetch_current_scope_for_member, background: true
  end

  scope "/", TechatWeb do
    pipe_through [:desktop]

    get "/desktop/notifications", DesktopNotificationsController, :index
  end

  scope "/", TechatWeb do
    pipe_through [:files]

    get "/uploads/:id", UploadController, :attachment
    get "/uploads/:id/thumbnail", UploadController, :thumbnail
    get "/photos/:id", UploadController, :photo
  end

  scope "/", TechatWeb do
    get "/healthz", HealthController, :show
    # The installed web app; no session, the same for everyone.
    get "/manifest.webmanifest", AppController, :manifest
    get "/sw.js", AppController, :service_worker
    # Public, zero-PII agent discovery (toggleable via TECHAT_AGENT_DISCOVERY).
    get "/llms.txt", DiscoveryController, :llms
    get "/.well-known/techat.json", DiscoveryController, :well_known
  end

  scope "/api", TechatWeb.Api do
    pipe_through :api

    get "/openapi.json", DiscoveryController, :openapi
    get "/skill.md", DiscoveryController, :skill
    get "/rooms", RoomController, :index
    get "/rooms/:room/pins", RoomController, :pins
    get "/rooms/:room/members", RoomController, :members
    get "/rooms/:room/messages", MessageController, :index
    post "/rooms/:room/messages", MessageController, :create
    post "/rooms/:room/files", FileController, :create
    get "/files/:id", FileController, :show
    patch "/messages/:id", MessageController, :update
    delete "/messages/:id", MessageController, :delete
    put "/messages/:id/reactions/:key", MessageController, :put_reaction
    delete "/messages/:id/reactions/:key", MessageController, :delete_reaction
    put "/messages/:id/pin", MessageController, :pin
    delete "/messages/:id/pin", MessageController, :unpin
    patch "/v1/messages/:id", MessageController, :update
    post "/v1/rooms/:room/questions", QuestionController, :create
    get "/messages/:id/thread", MessageController, :thread
    post "/rooms/:room/questions", QuestionController, :create
    get "/questions/:id", QuestionController, :show
    post "/questions/:id/withdraw", QuestionController, :withdraw
    get "/search", SearchController, :index
    get "/mentions", MentionController, :index
    post "/messages/:id/work", WorkController, :create
    get "/work/:id", WorkController, :show
    post "/work/:id/cancel", WorkController, :cancel
  end

  # The address carries a credential in its query: nothing it answers may
  # pass it on as a Referer.
  defp no_referrer(conn, _opts), do: put_resp_header(conn, "referrer-policy", "no-referrer")

  # A signed file address works with no Authorization header: the token in
  # its query names the file, member and bearer token, and access is checked
  # again when it is fetched (`TechatWeb.Api.FileAddress`).
  pipeline :api_file_address do
    plug :no_store
    plug :no_referrer
  end

  scope "/api", TechatWeb.Api do
    pipe_through :api_file_address

    get "/files/:id/download", FileController, :download
    get "/files/:id/thumbnail", FileController, :thumbnail
  end

  scope "/api/admin", TechatWeb.Api do
    pipe_through :api_admin

    get "/outbound", AdminController, :outbound
    post "/outbound/pause", AdminController, :pause
    post "/outbound/resume", AdminController, :resume
  end

  scope "/hooks", TechatWeb do
    pipe_through :hooks

    post "/alerts/:id", RoomAlertController, :create
  end

  scope "/api/connector", TechatWeb.Api do
    pipe_through :connector

    get "/work", ConnectorController, :take
    get "/work/:id", ConnectorController, :show
    post "/work/:id/started", ConnectorController, :started
    post "/work/:id/finished", ConnectorController, :finished
    post "/work/:id/declined", ConnectorController, :declined
    post "/work/:id/progress", ConnectorController, :progress
  end

  scope "/mcp", TechatWeb.Mcp do
    pipe_through :mcp

    post "/", Controller, :create
  end

  # GET, DELETE and the rest: 405, with or without a token.
  scope "/mcp", TechatWeb.Mcp do
    match :*, "/", Controller, :not_allowed
  end

  # Anything else under /api, signed in or not, is the same JSON 404.
  scope "/api", TechatWeb.Api do
    match :*, "/*path", NotFoundController, :show
  end

  # Enable LiveDashboard in development
  if Application.compile_env(:techat, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: TechatWeb.Telemetry
    end
  end
end
