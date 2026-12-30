defmodule Techat.ServingLock do
  @moduledoc """
  Marks the data folder as in use by a running server or by a restore, one
  at a time: a restore cannot replace it underneath the app, and a server
  cannot start on it while a restore works there, nor beside another server.

  A restore holds it too, from its start to its end (`Techat.Backup`).
  The server holds `Techat.FileLock` on `serving.lock` in the data folder
  for as long as it runs, so there is never a stale marker to clean up. A
  GenServer only so the open file lives as long as the app.
  """
  use GenServer

  @file_name "serving.lock"

  @doc """
  Takes the lock on the data folder (`:dir`, by default `Techat.Data.dir!/0`),
  then runs `:on_lock`. Refuses to start while another server or a restore
  holds it, or when it cannot be taken; `:on_refused` is given the reason
  first.
  """
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, Keyword.take(opts, [:name]))

  @doc "The lock file in the data folder `dir`."
  def path(dir), do: Path.join(dir, @file_name)

  @doc "True while a running server or a restore holds the lock on the data folder `dir`."
  def held?(dir), do: Techat.FileLock.held?(path(dir))

  @doc """
  Takes the lock on the data folder `dir` for the calling process:
  `{:ok, lock}`, to be let go with `Techat.FileLock.release/1`, or
  `{:error, :busy | :unseen | sentence}` (`Techat.FileLock.take/1`).
  """
  def take(dir) do
    with refused when is_atom(refused) <- Techat.FileLock.take(path(dir)), do: {:error, refused}
  end

  # Takes the lock, then runs `:on_lock` (what the server clears at start),
  # so a second server never touches the folder of one already running.
  @impl true
  def init(opts) do
    dir = opts[:dir] || Techat.Data.dir!()

    case take(dir) do
      {:ok, lock} ->
        # So `terminate/2` runs, and lets go at once, when the app stops.
        Process.flag(:trap_exit, true)
        if on_lock = opts[:on_lock], do: on_lock.()
        {:ok, lock}

      {:error, reason} ->
        sentence = refusal(reason, dir)
        if on_refused = opts[:on_refused], do: on_refused.(sentence)
        {:stop, sentence}
    end
  end

  defp refusal(:busy, dir) do
    if Techat.RestoreLock.running?(dir),
      do: "a restore is running on the data folder #{dir}; start techat when it has finished",
      else: "another techat server is already using the data folder #{dir}"
  end

  # Not served half held: a restore could not see this server.
  defp refusal(:unseen, dir) do
    "a program that is paused or hung (a techatctl command, perhaps) is holding " <>
      "#{path(dir)}, so techat did not start. End that program, then start techat again."
  end

  defp refusal(sentence, _dir),
    do: "#{sentence}, so techat did not start. Put that right, then start techat again."

  @impl true
  def terminate(_reason, lock), do: Techat.FileLock.release(lock)
end
