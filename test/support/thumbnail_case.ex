defmodule Techat.ThumbnailCase do
  @moduledoc "Runs the thumbnail worker inside each test's shared SQL sandbox."
  use ExUnit.CaseTemplate

  alias Techat.Uploads.{Thumbnailer, Thumbnails}

  using do
    quote do
      import Techat.ThumbnailCase, only: [thumbnail_config: 1, restart_worker: 0]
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
    stop_supervised!(Thumbnailer)
    new = start_supervised!(Thumbnailer)
    assert new != old
  end

  def thumbnail_config(opts) do
    old = Application.get_env(:techat, Thumbnails, [])
    Application.put_env(:techat, Thumbnails, Keyword.merge(old, opts))
    on_exit(fn -> Application.put_env(:techat, Thumbnails, old) end)
  end
end
