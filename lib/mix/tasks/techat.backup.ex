defmodule Mix.Tasks.Techat.Backup do
  @shortdoc "Backs up the data folder to one .tar.gz file"
  @moduledoc """
  Writes a backup of the data folder to a new file, while the app runs:

      mix techat.backup techat-2026-12-01.tar.gz

  The file holds a consistent copy of the database, the uploaded files, the
  push keys and the generated secret, with a manifest of counts and
  checksums. It holds secrets, so it is readable by its owner only; keep it
  somewhere safe. In a release: `techatctl backup FILE` (`Techat.Backup`).
  """
  use Mix.Task

  @impl Mix.Task
  def run([file]) do
    Mix.Task.run("app.config")
    Techat.Release.backup(file) |> Mix.Tasks.Techat.Agent.finish()
  end

  def run(_args), do: Mix.raise("Usage: mix techat.backup FILE")
end
