defmodule Mix.Tasks.Techat.Search.Rebuild do
  @shortdoc "Rebuilds the search index from the messages"
  @moduledoc """
  Drops the search index and builds it again from the messages, in batches,
  then says how many it indexed:

      mix techat.search.rebuild

  The index is a cache, so nothing is lost. Run it if search ever disagrees
  with the messages (a restore rebuilds it when it is empty). The chat can
  keep running; until the task finishes, search finds only the messages
  indexed so far. Exits 0 when done. In a release: `techatctl search rebuild`.
  """
  use Mix.Task

  @impl Mix.Task
  def run(_args) do
    Mix.Task.run("app.config")
    Techat.Release.rebuild_search() |> Mix.Tasks.Techat.Agent.finish()
  end
end
