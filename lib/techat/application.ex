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
    # Before anything is written or migrated: a database a newer techat has
    # migrated stops the start with one sentence and exit status 1.
    refuse_newer_database()
    TechatWeb.RemoteIp.configure(Application.get_env(:techat, :trusted_proxies))
    # No token or signing secret ever reaches a log line.
    Techat.LogRedact.install()
    tool? = Application.get_env(:techat, :tool, false)
    # The install's own push keys, made on the first start (a command
    # leaves that to the server, or makes them when it needs them).
    if not tool?, do: Techat.Push.Keys.ensure!()

    # The desktop app's server stops when the app that started it is
    # gone (TECHAT_STOP_ON_STDIN_CLOSE); nothing else starts it.
    children =
      serving_lock(not tool? and Phoenix.Endpoint.server?(:techat, TechatWeb.Endpoint)) ++
        Techat.StdinWatch.children() ++
        [
          TechatWeb.Telemetry,
          Techat.Repo,
          {Ecto.Migrator,
           repos: Application.fetch_env!(:techat, :ecto_repos), skip: skip_migrations?()},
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
      if not tool? and Phoenix.Endpoint.server?(:techat, TechatWeb.Endpoint) do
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
  defp serving_lock(true) do
    [
      {Techat.ServingLock, name: Techat.ServingLock, on_lock: &on_lock/0}
    ]
  end

  defp serving_lock(false) do
    File.mkdir_p!(Techat.Uploads.Storage.pending_dir())
    []
  end

  # What the last run left behind: files half uploaded, and the working
  # folder of a backup or restore that was killed. A restore killed while it
  # moved files is undone first; when it cannot be, techat does not start,
  # since the folder may hold no database and a new one would be made.
  defp on_lock do
    case Techat.Backup.Swap.undo_interrupted(Techat.Data.dir!()) do
      {:ok, messages} ->
        Enum.each(messages, &Logger.warning/1)

      {:error, reason} ->
        raise "A restore was interrupted and could not be undone: #{reason}. Nothing was deleted; " <>
                "put that right, then start techat again."
    end

    Techat.Uploads.Storage.reset_pending!()

    if message =
         Techat.Backup.Staging.swept_message(Techat.Backup.Staging.sweep(Techat.Data.dir!())),
       do: Logger.warning(message)
  end

  defp refuse_newer_database do
    case Techat.SchemaCheck.check() do
      :ok ->
        :ok

      {:error, sentence} ->
        Techat.SchemaCheck.print_refusal(sentence)
        System.halt(1)
    end
  end

  defp child_module(%{id: id}), do: id
  defp child_module({module, _opts}), do: module
  defp child_module(module), do: module

  defp skip_migrations?() do
    # By default, sqlite migrations are run when using a release
    System.get_env("RELEASE_NAME") == nil
  end
end
