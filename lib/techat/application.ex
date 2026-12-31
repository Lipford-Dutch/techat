defmodule Techat.Application do
  @moduledoc false

  use Application

  require Logger

  # Not started for a command run beside a running server
  # (`Techat.Release`), which must not sweep, checkpoint or take its port.
  @server_only [
    Techat.Uploads.Sweeper,
    Techat.Work.Sweeper,
    Techat.Retention.Sweeper,
    Techat.Accounts.AccessWatch,
    Techat.Checkpointer,
    Techat.Link.Worker,
    Techat.StdinWatch,
    TechatWeb.Endpoint
  ]

  @impl true
  def start(_type, _args) do
    tool? = Application.get_env(:techat, :tool, false)
    server? = not tool? and Phoenix.Endpoint.server?(:techat, TechatWeb.Endpoint)
    # Before anything is written or migrated: a restore that is running or
    # was cut short, or a database a newer techat has migrated, stops the
    # start with one sentence and exit status 1. No restore starts from here
    # on; a server takes a lock of its own for that (`serving_lock/1`).
    lock = if not server?, do: refuse(Techat.RestoreLock.share(Techat.Data.dir!()))
    refuse(Techat.Backup.unfinished_restore(Techat.Data.dir!()))
    refuse(Techat.SchemaCheck.check())
    TechatWeb.RemoteIp.configure(Application.get_env(:techat, :trusted_proxies))
    # No token or signing secret ever reaches a log line.
    Techat.LogRedact.install()
    # The install's own push keys, made on the first start (a command
    # leaves that to the server, or makes them when it needs them). A server
    # does so once the data folder is its own (`on_lock/0`).
    if not tool? and not server?, do: Techat.Push.Keys.ensure!()

    # The desktop app's server stops when the app that started it is
    # gone (TECHAT_STOP_ON_STDIN_CLOSE); nothing else starts it.
    children =
      if(server?, do: serving_lock(), else: beside_a_server(lock)) ++
        Techat.StdinWatch.children() ++
        [
          TechatWeb.Telemetry,
          Techat.Repo,
          {Ecto.Migrator,
           repos: Application.fetch_env!(:techat, :ecto_repos),
           skip: skip_migrations?(),
           migrator: &refuse(Techat.Backup.Database.run_migrations(&1, &2, &3))},
          # One-shot startup sweep before Techat.Webhooks.Tasks begins work.
          %{
            id: :fail_interrupted_webhooks,
            start: {Techat.Webhooks, :fail_interrupted_deliveries_on_boot, []},
            restart: :temporary
          },
          # Before anything can be posted: which images waiting for a
          # thumbnail the last server left. Must stay ahead of the worker
          # and the endpoint.
          %{
            id: :thumbnails_server_starting,
            start: {Techat.Uploads.Thumbnailer, :server_starting, []},
            restart: :temporary
          },
          # While there is no owner, a server prints a new setup code
          # for /setup from another machine.
          Techat.Accounts.SetupCode,
          {Phoenix.PubSub, name: Techat.PubSub},
          # Who is here; needs PubSub, so it starts after it.
          TechatWeb.Presence,
          Techat.Accounts.SignInLimiter,
          {Techat.Limiter, name: Techat.Link.PairLimiter, window: fn -> 60 end},
          Techat.Chat.PostLimiter,
          Techat.Chat.ActionLimiter,
          Techat.Accounts.AgentLimiter,
          Techat.Uploads.UploadLimiter,
          Techat.Uploads.ByteLimiter,
          # Makes image thumbnails one at a time; the only caller of libvips.
          Techat.Uploads.Thumbnailer,
          Techat.Uploads.Sweeper,
          Techat.Search.SearchLimiter,
          Techat.Work.ConnectorLimiter,
          Techat.Work.Sweeper,
          Techat.Retention.Sweeper,
          # Sees deactivations and owner changes made by `techatctl`.
          Techat.Accounts.AccessWatch,
          Techat.Push.Throttle,
          # Outbound webhook deliveries, each in its own task.
          {Task.Supervisor, name: Techat.Webhooks.Tasks, max_children: 200},
          # Sends run here; the outbox keeps at most 50 at once.
          {Task.Supervisor, name: Techat.Push.Tasks, max_children: 100},
          Techat.Push.Outbox,
          Techat.Push.Dispatch,
          Techat.Checkpointer,
          Techat.Link.Worker,
          # Start to serve requests, typically the last entry
          TechatWeb.Endpoint
        ]

    children =
      if tool?,
        do: Enum.reject(children, &(child_module(&1) in @server_only)),
        else: children

    # The setup code and the one-shot start-up steps run in a server
    # only: not in commands, tests or `mix run`, where no endpoint serves.
    children =
      if server? do
        children
      else
        Enum.reject(
          children,
          &(child_module(&1) in [
              Techat.Accounts.SetupCode,
              :fail_interrupted_webhooks,
              :thumbnails_server_starting
            ])
        )
      end

    opts = [strategy: :one_for_one, name: Techat.Supervisor]
    Supervisor.start_link(children, opts)
  end

  @impl true
  def config_change(changed, _new, removed) do
    TechatWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  # A server takes the data folder first: no other server may use it, and
  # files left mid-upload by its last run are of no use now. Anything else
  # (tests, `mix run`, a command) only makes sure the upload folder exists.
  defp serving_lock do
    [
      {Techat.ServingLock,
       name: Techat.ServingLock, on_lock: &on_lock/0, on_refused: &refuse({:error, &1})}
    ]
  end

  defp beside_a_server(lock) do
    File.mkdir_p!(Techat.Uploads.Storage.pending_dir())
    [{Techat.RestoreLock, lock}]
  end

  # What the last run left behind: files half uploaded, and the working
  # folder of a backup or restore that was killed. No restore moves files
  # from here on; one killed since the check in `start/2` is seen here.
  defp on_lock do
    refuse(Techat.Backup.unfinished_restore(Techat.Data.dir!()))
    # Read before the folder was the server's own; a restore may have
    # finished in between.
    refuse(Techat.SecretKey.settle())
    # So that it belongs to the user the server runs as, whoever runs the
    # first command.
    Techat.RestoreLock.make(Techat.Data.dir!())
    Techat.Push.Keys.ensure!()
    Techat.Uploads.Storage.reset_pending!()

    if message =
         Techat.Backup.Staging.swept_message(Techat.Backup.Staging.sweep(Techat.Data.dir!())),
       do: Logger.warning(message)
  end

  defp refuse(:ok), do: :ok
  defp refuse({:ok, value}), do: value

  defp refuse({:error, sentence}) do
    Techat.SchemaCheck.print_refusal(sentence)
    System.halt(1)
  end

  defp child_module(%{id: id}), do: id
  defp child_module({module, _opts}), do: module
  defp child_module(module), do: module

  defp skip_migrations?() do
    # By default, sqlite migrations are run when using a release
    System.get_env("RELEASE_NAME") == nil
  end
end
