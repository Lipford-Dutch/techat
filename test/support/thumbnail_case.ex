defmodule Techat.ThumbnailCase do
  @moduledoc "Runs the thumbnail worker inside each test's shared SQL sandbox."
  use ExUnit.CaseTemplate

  alias Techat.Uploads.{Thumbnailer, Thumbnails}

  using do
    quote do
      import Techat.ThumbnailCase,
        only: [
          hold_jobs: 0,
          thumbnail_config: 1,
          restart_worker: 0,
          start_server: 0,
          start_server: 1
        ]
    end
  end

  # Only one worker can be registered. Give the name back to the app
  # when this synchronous test module finishes.
  setup_all do
    :ok = Supervisor.terminate_child(Techat.Supervisor, Thumbnailer)
    on_exit(fn -> {:ok, _} = Supervisor.restart_child(Techat.Supervisor, Thumbnailer) end)
  end

  setup do
    thumbnail_config(auto: true)
    # The row changes before the worker reloads and broadcasts the message.
    # ExUnit stops supervised children before DataCase releases the sandbox.
    start_supervised!(Thumbnailer)
    :ok
  end

  def restart_worker do
    old = Process.whereis(Thumbnailer)
    lose_worker()
    new = start_supervised!(Thumbnailer)
    assert new != old
  end

  @doc """
  Makes this VM a server that starts now, in the order the application
  does: the lock on the data folder, the line between what the last server
  left and what is posted since, then a worker. `before_worker` runs between
  the last two.
  """
  def start_server(before_worker \\ fn -> :ok end) do
    if Process.whereis(Thumbnailer), do: lose_worker()

    if !Process.whereis(Techat.ServingLock),
      do: start_supervised!({Techat.ServingLock, name: Techat.ServingLock})

    on_exit(fn ->
      for key <- [:server, :closing], do: :persistent_term.erase({Thumbnailer, key})
    end)

    :ignore = Thumbnailer.server_starting()
    before_worker.()
    start_supervised!(Thumbnailer)
  end

  # The worker is gone as if it had died: it does nothing about the images it
  # had (`terminate/2` is for a server told to stop). Killed, the test's
  # supervisor would start it again at once.
  defp lose_worker do
    :sys.replace_state(Thumbnailer, &%{&1 | server: nil})
    stop_supervised!(Thumbnailer)
  end

  @doc """
  Every thumbnail job from now on stops before it renders and stays there
  until it is killed, so a test decides how it ends however fast the
  machine is. The test is sent `{:held, job, upload_id}` for each. Returns
  a function that lets later jobs run.
  """
  def hold_jobs do
    test = self()
    id = "hold-jobs-#{System.unique_integer()}"

    :telemetry.attach(
      id,
      [:techat, :thumbnail, :render],
      fn _, _, %{upload_id: upload_id}, _ ->
        send(test, {:held, self(), upload_id})
        Process.sleep(:infinity)
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)
    fn -> :telemetry.detach(id) end
  end

  def thumbnail_config(opts) do
    old = Application.get_env(:techat, Thumbnails, [])
    Application.put_env(:techat, Thumbnails, Keyword.merge(old, opts))
    on_exit(fn -> Application.put_env(:techat, Thumbnails, old) end)
  end
end
