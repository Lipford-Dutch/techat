defmodule Mix.Tasks.Techat.Restore do
  @shortdoc "Restores a backup into the data folder"
  @moduledoc """
  Restores a file written by `mix techat.backup`. Stop the server first:

      mix techat.restore techat-2026-12-01.tar.gz
      mix techat.restore techat-2026-12-01.tar.gz --force

  It checks the whole archive before it changes anything and refuses one
  that fails its checksums, holds a link or a path outside the data folder,
  or comes from a newer techat. A data folder that already holds data is
  replaced only with `--force`, and what it held is moved into
  `before-restore-<time>/` in the data folder, never deleted. The restored
  database is migrated to this version. In a release: `techatctl restore`.
  """
  use Mix.Task

  @impl Mix.Task
  def run([file]), do: restore(file, false)
  def run([file, "--force"]), do: restore(file, true)
  def run(_args), do: Mix.raise("Usage: mix techat.restore FILE [--force]")

  defp restore(file, force) do
    Mix.Task.run("app.config")
    Techat.Release.restore(file, force) |> Mix.Tasks.Techat.Agent.finish()
  end
end
