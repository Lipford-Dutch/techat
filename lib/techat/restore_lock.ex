defmodule Techat.RestoreLock do
  @moduledoc """
  Keeps a restore and whatever opens the database apart, through
  `restore.lock` in the data folder.

  A restore holds it alone, from its start to its end, and before the lock a
  server holds (`Techat.ServingLock`), so while either is refused this says
  whether a restore is the reason. Everything else that opens the database
  without being the server shares it for as long as it runs: `techatctl`
  commands, `mix run` and a backup, any number of them, beside a server or
  not. A restore is refused while one of them runs, and they while a restore
  does.
  """
  use GenServer

  alias Techat.FileLock

  @file_name "restore.lock"

  @doc "The lock file in the data folder `dir`."
  def path(dir), do: Path.join(dir, @file_name)

  @doc """
  Makes the lock file in `dir` if there is none, so that it belongs to
  whoever calls this. When it cannot, whoever needs it next says why.
  """
  def make(dir), do: if(not File.exists?(path(dir)), do: File.touch(path(dir)))

  @doc "True while a restore works on the data folder `dir`."
  def running?(dir), do: state(dir) == :held

  @doc "Whether a restore holds the lock on `dir` (`Techat.FileLock.state/1`)."
  def state(dir), do: FileLock.state(path(dir))

  @doc """
  Takes the lock alone, for a restore: `{:ok, lock}`, or `{:error, reason}`
  while another restore or a command has it, or when it cannot be taken.
  """
  def take(dir) do
    case FileLock.take_alone(path(dir)) do
      {:ok, lock} ->
        {:ok, lock}

      :busy ->
        if running?(dir),
          do: {:error, "another restore is running on #{dir}; wait until it has finished"},
          else:
            {:error,
             "a techatctl command is using the database in #{dir}; wait until it has " <>
               "finished, or end it, and try again"}

      {:error, sentence} ->
        {:error, cannot(sentence)}
    end
  end

  @doc "Shares the lock: `{:ok, lock}`, or `{:error, reason}` while a restore runs."
  def share(dir) do
    case FileLock.share(path(dir)) do
      {:ok, lock} ->
        {:ok, lock}

      :busy ->
        {:error, "a restore is running on the data folder #{dir}; wait until it has finished"}

      {:error, sentence} ->
        {:error, cannot(sentence)}
    end
  end

  defp cannot(sentence),
    do: "#{sentence}, so nothing was started or changed. Put that right, then try again"

  @doc "Runs `fun` with the lock shared; `{:error, reason}` while a restore runs."
  def sharing(dir, fun) do
    with {:ok, lock} <- share(dir) do
      try do
        fun.()
      after
        FileLock.release(lock)
      end
    end
  end

  @doc "Keeps a lock taken with `share/1` for as long as the app runs."
  def start_link(lock), do: GenServer.start_link(__MODULE__, lock)

  @impl true
  def init(lock), do: {:ok, lock}
end
