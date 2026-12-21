defmodule Mix.Tasks.Techat.Uploads.Strip do
  @shortdoc "Removes metadata from images stored before it was removed on upload"
  @moduledoc """
  Removes location, camera and other metadata from the JPEG, PNG and WebP
  files stored before techat removed it on upload, in place, and says how
  many it changed:

      mix techat.uploads.strip

  The chat can keep running. Running it again changes nothing. In a
  release: `techatctl uploads strip`.
  """
  use Mix.Task

  @impl Mix.Task
  def run(_args) do
    Mix.Task.run("app.config")
    Techat.Release.strip_uploads() |> Mix.Tasks.Techat.Agent.finish()
  end
end
