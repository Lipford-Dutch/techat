defmodule Mix.Tasks.Techat.Uploads.Thumbnails do
  @shortdoc "Makes thumbnails for images stored before they existed"
  @moduledoc """
  Makes thumbnails for the image attachments stored before techat made
  them (and tries again those the server could not queue), one at a time,
  and says how many it made, skipped and could not make:

      mix techat.uploads.thumbnails

  The chat can keep running. Running it again makes only what is still
  missing, and a run that was stopped picks up where it left off. In a
  release: `techatctl uploads thumbnails`.
  """
  use Mix.Task

  @impl Mix.Task
  def run(_args) do
    Mix.Task.run("app.config")
    Techat.Release.thumbnail_uploads() |> Mix.Tasks.Techat.Agent.finish()
  end
end
