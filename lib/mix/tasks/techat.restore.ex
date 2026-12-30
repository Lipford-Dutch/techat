defmodule Mix.Tasks.Techat.Restore do
  @shortdoc "Restores a backup into the data folder"
  @moduledoc """
  Restores a file written by `mix techat.backup`. Stop the server first:

      mix techat.restore techat-2026-12-01.tar.gz
      mix techat.restore techat-2026-12-01.tar.gz --force
      mix techat.restore techat-2026-12-01.tar.gz --keep-connections
      mix techat.restore --undo

  It checks the whole archive before it changes anything and refuses one
  that fails its checksums, holds a link or a path outside the data folder,
  or comes from a newer techat. A data folder that already holds data is
  replaced only with `--force`, and what it held is moved into
  `before-restore-<time>/` in the data folder, never deleted. The restored
  database is migrated to this version, and its outbound webhooks and push
  notifications are paused until an owner resumes them, unless `--keep-connections`. In a
  release: `techatctl restore`.

  A restore that was killed while it moved files leaves a data folder no
  server starts on; `--undo` puts it back as it was before that restore.
  """
  use Mix.Task

  @impl Mix.Task
  def run(["--undo"]) do
    Mix.Task.run("app.config")
    Mix.Tasks.Techat.Agent.finish(Techat.Release.stoppable(&Techat.Release.undo_restore/0))
  end

  def run([file | flags]) do
    if flags -- ["--force", "--keep-connections"] != [] do
      Mix.raise("Usage: mix techat.restore FILE [--force] [--keep-connections]")
    end

    Mix.Task.run("app.config")

    fn -> Techat.Release.restore(file, "--force" in flags, "--keep-connections" in flags) end
    |> Techat.Release.stoppable()
    |> Mix.Tasks.Techat.Agent.finish()
  end

  def run(_args), do: Mix.raise("Usage: mix techat.restore FILE [--force] [--keep-connections]")
end
