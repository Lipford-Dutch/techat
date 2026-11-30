defmodule Mix.Tasks.Techat.Search.Rebuild do
  @shortdoc "Rebuilds the search index from the messages"
  @moduledoc """
  Drops the search index and builds it again from the messages, in batches,
  then says how many it indexed:

      mix techat.search.rebuild

  The index is a cache, so nothing is lost. Run it after restoring a backup,
  or if search ever disagrees with the messages. The chat can keep running;
  until the task finishes, search finds only the messages indexed so far.
  Exits 0 when done.
  """
  use Mix.Task

  @impl Mix.Task
  def run(_args) do
    # Only this task's own line goes to the terminal; the app's start is silent
    # (in dev it would log about the file watcher, which this task does not use).
    Logger.configure(level: :none)
    Mix.Task.run("app.start")
    Logger.configure(level: :warning)

    {:ok, count} = Techat.Search.rebuild()
    Mix.shell().info("Indexed #{count} #{if count == 1, do: "message", else: "messages"}.")
  end
end
