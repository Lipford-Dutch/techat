defmodule Techat.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    TechatWeb.RemoteIp.configure(Application.get_env(:techat, :trusted_proxies))
    # Files left mid-upload by the last run are of no use now.
    Techat.Uploads.Storage.reset_pending!()
    # The install's own push keys, made on the first start.
    Techat.Push.Keys.ensure!()

    children = [
      TechatWeb.Telemetry,
      Techat.Repo,
      {Ecto.Migrator,
       repos: Application.fetch_env!(:techat, :ecto_repos), skip: skip_migrations?()},
      {DNSCluster, query: Application.get_env(:techat, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Techat.PubSub},
      # Who is here; needs PubSub, so it starts after it.
      TechatWeb.Presence,
      Techat.Accounts.SignInLimiter,
      Techat.Chat.PostLimiter,
      Techat.Chat.ActionLimiter,
      Techat.Accounts.AgentLimiter,
      Techat.Uploads.UploadLimiter,
      Techat.Uploads.ByteLimiter,
      Techat.Uploads.Sweeper,
      Techat.Search.SearchLimiter,
      Techat.Work.ConnectorLimiter,
      Techat.Work.Sweeper,
      Techat.Push.Throttle,
      # Sends run here; the outbox keeps at most 50 at once.
      {Task.Supervisor, name: Techat.Push.Tasks, max_children: 100},
      Techat.Push.Outbox,
      Techat.Push.Dispatch,
      Techat.Checkpointer,
      # Start to serve requests, typically the last entry
      TechatWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Techat.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    TechatWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  defp skip_migrations?() do
    # By default, sqlite migrations are run when using a release
    System.get_env("RELEASE_NAME") == nil
  end
end
