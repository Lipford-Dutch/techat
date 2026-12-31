defmodule Mix.Tasks.Techat.Restore do
  @shortdoc "Restores a backup into the data folder"
  @moduledoc """
  Restores a file written by `mix techat.backup`. Stop the server first:

      mix techat.restore techat-2026-12-01.tar.gz
      mix techat.restore techat-2026-12-01.tar.gz --force
      mix techat.restore techat-2026-12-01.tar.gz --keep-connections
      mix techat.restore techat.tar.gz --backup 2
      mix techat.restore --undo

  It checks the whole archive before it changes anything and refuses one
  that fails its checksums, holds a link or a path outside the data folder,
  or comes from a newer techat. A data folder that already holds data is
  replaced only with `--force`, and what it held is moved into
  `before-restore-<time>/` in the data folder, never deleted. The restored
  database is migrated to this version, and its outbound webhooks and push
  notifications are paused until an owner resumes them, unless `--keep-connections`. In a
  release: `techatctl restore`.

  A file with several backups in it, one after the other, is refused with a
  list of them; `--backup N` says which.

  A restore that was killed while it moved files leaves a data folder no
  server starts on; `--undo` puts it back as it was before that restore.
  """
  use Mix.Task

  @usage "Usage: mix techat.restore FILE [--force] [--keep-connections] [--backup N]"

  @impl Mix.Task
  def run(["--undo"]) do
    Mix.Task.run("app.config")
    Mix.Tasks.Techat.Agent.finish(Techat.Release.stoppable(&Techat.Release.undo_restore/0))
  end

  def run(["--undo" | _]), do: Mix.raise(@usage)

  def run([file | flags]) do
    opts =
      case Techat.Release.restore_options(flags) do
        {:ok, opts} -> opts
        {:error, sentence} -> Mix.raise(sentence)
        :error -> Mix.raise(@usage)
      end

    Mix.Task.run("app.config")

    fn -> Techat.Release.restore(file, opts) end
    |> Techat.Release.stoppable()
    |> Mix.Tasks.Techat.Agent.finish()
  end

  def run(_args), do: Mix.raise(@usage)
end
