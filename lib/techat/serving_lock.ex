defmodule Techat.ServingLock do
  @moduledoc """
  Marks the data folder as in use by a running server, so a restore can
  refuse to replace it underneath the app and a second server cannot start
  on the same folder.

  The server holds `Techat.FileLock` on `serving.lock` in the data folder
  for as long as it runs, so there is never a stale marker to clean up. A
  GenServer only so the open file lives as long as the app.
  """
  use GenServer

  @file_name "serving.lock"

  @doc """
  Takes the lock on the data folder (`:dir`, by default `Techat.Data.dir!/0`),
  then runs `:on_lock`. Refuses to start while another server holds it.
  """
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, Keyword.take(opts, [:name]))

  @doc "The lock file in the data folder `dir`."
  def path(dir), do: Path.join(dir, @file_name)

  @doc "True while a running server holds the lock on the data folder `dir`."
  def held?(dir), do: Techat.FileLock.held?(path(dir))

  # Takes the lock, then runs `:on_lock` (what the server clears at start),
  # so a second server never touches the folder of one already running.
  @impl true
  def init(opts) do
    dir = opts[:dir] || Techat.Data.dir!()

    case Techat.FileLock.take(path(dir)) do
      {:ok, lock} ->
        # So `terminate/2` runs, and lets go at once, when the app stops.
        Process.flag(:trap_exit, true)
        if on_lock = opts[:on_lock], do: on_lock.()
        {:ok, lock}

      :busy ->
        {:stop, "another techat server is already using the data folder #{dir}"}

      # Not served half held: a restore could not see this server.
      :unseen ->
        {:stop,
         "a program that is paused or hung (a techatctl command, perhaps) is holding " <>
           "#{path(dir)}, so techat did not start. End that program, then start techat again."}
    end
  end

  @impl true
  def terminate(_reason, lock), do: Techat.FileLock.release(lock)
end
