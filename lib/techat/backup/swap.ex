defmodule Techat.Backup.Swap do
  @moduledoc """
  The last step of a restore: what the data folder holds moves into
  `before-restore-<time>/` and the restored files move in, all by renames.

  The renames are many, and the process can be killed between any two. So
  the first thing written, into the `before-restore-<time>/` folder, is a
  journal (`.swap.json`) of what is about to move, and the last thing done
  is to remove it: that one step is the moment the restore has happened.
  While it is there, the folder holds neither the old data nor the new, and
  nothing starts on it (`Techat.Backup.unfinished_restore/1`). A journal
  still there when no restore is running is one that was cut short, and
  `undo_interrupted/2` puts everything back as it was before it. It works
  from any point, its own interruption included, and nothing is ever
  deleted: restored files already in place move into `unfinished-restore/`
  beside the journal.

  What was replaced is never inside the staging folder, which
  `Techat.Backup.Staging.sweep/1` removes.
  """

  @journal ".swap.json"
  @unfinished "unfinished-restore"
  # Beside a database someone opened after the restore was cut short.
  @sidecars ~w(techat.db-wal techat.db-shm)

  @doc """
  Moves the names `out` out of `dir` and `incoming` from the folder `new`
  into it, for the restore working in the staging folder named `staging`.
  Returns `{:ok, kept}`, the folder holding what was replaced (nil when
  there was nothing), or `{:error, reason}` with the data folder as it was.
  """
  def run(dir, staging, new, out, incoming, opts \\ []) do
    kept = Path.join(dir, kept_name())
    File.mkdir!(kept)
    # Empty yet, and private like the rest.
    File.chmod!(kept, 0o700)
    journal = Jason.encode!(%{"staging" => staging, "out" => out, "in" => incoming})
    write_journal!(kept, journal)

    moves =
      for(name <- out, do: {Path.join(dir, name), Path.join(kept, name)}) ++
        for name <- incoming, do: {Path.join(new, name), Path.join(dir, name)}

    case renames(moves, opts[:after_rename] || fn _to -> :ok end) do
      :ok ->
        File.rm!(Path.join(kept, @journal))

        if out == [] do
          File.rmdir(kept)
          {:ok, nil}
        else
          {:ok, kept}
        end

      {:error, reason} ->
        # What had moved in goes back where it came from.
        case undo(dir, kept, new, fn _to -> :ok end) do
          {:ok, _aside?} -> {:error, reason <> "; the data folder is unchanged"}
          {:error, undo_reason} -> {:error, "#{reason}; #{undo_reason}"}
        end
    end
  end

  # Renamed into place, so a journal that can be read is whole.
  defp write_journal!(kept, journal) do
    partial = Path.join(kept, @journal <> ".partial")
    File.write!(partial, journal, [:exclusive, :sync])
    File.chmod!(partial, 0o600)
    File.rename!(partial, Path.join(kept, @journal))
  end

  defp kept_name do
    stamp = DateTime.utc_now() |> Calendar.strftime("%Y%m%dT%H%M%SZ")
    "before-restore-#{stamp}-#{Base.encode16(:crypto.strong_rand_bytes(4), case: :lower)}"
  end

  defp renames([], _hook), do: :ok

  defp renames([{from, to} | rest], hook) do
    case File.rename(from, to) do
      :ok ->
        hook.(to)
        renames(rest, hook)

      {:error, reason} ->
        {:error, "#{from} could not be moved (#{reason})"}
    end
  end

  @doc """
  The restores that have begun to move files in `dir` and have not finished,
  whether still running or cut short: one entry for each.
  """
  def interrupted(dir) do
    # Listed, not matched as one pattern: `dir` may hold a `[` or a `*`.
    names = if File.dir?(dir), do: Enum.sort(File.ls!(dir)), else: []

    journals =
      for "before-restore-" <> _ = name <- names,
          kept = Path.join(dir, name),
          exists?(Path.join(kept, @journal)),
          do: {:journal, kept}

    journals ++ Enum.map(old_folders(dir), &{:old, &1})
  end

  @doc "True while one of those `interrupted/1` returned is still running."
  def running?(dir, found) do
    # Techat 1.5.1 and older hold only the staging folder's lock.
    Techat.ServingLock.held?(dir) or
      Enum.any?(found, &(match?({:journal, _}, &1) and in_use?(dir, elem(&1, 1))))
  end

  @doc """
  Puts the data folder back as it was before any restore that was cut short
  while it moved files. Returns `{:ok, messages}`, a sentence for each, or
  `{:error, reason}` when one could not be undone: then `dir` is not to be
  used, and nothing in it has been deleted.

  Only for the holder of the lock on `dir` (`Techat.ServingLock`).
  """
  def undo_interrupted(dir, opts \\ []) do
    hook = opts[:after_rename] || fn _to -> :ok end

    Enum.reduce_while(interrupted(dir), {:ok, []}, fn found, {:ok, messages} ->
      case resolve(dir, found, hook) do
        {:ok, message} -> {:cont, {:ok, messages ++ [message]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp resolve(dir, {:journal, kept}, hook) do
    # Techat 1.5.1 and older hold only this lock while they restore.
    if in_use?(dir, kept) do
      {:error, "a restore is still moving files in #{dir}; wait until it has finished"}
    else
      with {:ok, aside?} <- undo(dir, kept, Path.join(kept, @unfinished), hook) do
        {:ok,
         "A restore was interrupted before it finished, so the data folder was put back as it was before it" <>
           if(aside?,
             do: "; what it had restored so far is in #{Path.join(kept, @unfinished)}.",
             else: "."
           )}
      end
    end
  end

  # What version 1.0.0 left: the replaced files inside the staging folder,
  # with no journal to say how far it got. Kept for a person to look at.
  defp resolve(dir, {:old, old}, _hook) do
    kept = Path.join(dir, kept_name())

    case File.rename(old, kept) do
      :ok ->
        {:ok,
         "A restore was interrupted before it finished. What the data folder held before it is in #{kept}; " <>
           "run the restore again, or stop techat and move those files back."}

      {:error, reason} ->
        {:error, "#{old} holds the data from before a restore and could not be moved (#{reason})"}
    end
  end

  defp old_folders(dir) do
    for staging <- Techat.Backup.Staging.stale(dir),
        old = Path.join(staging, "old"),
        Techat.Backup.Staging.holds_replaced_data?(staging),
        do: old
  end

  defp in_use?(dir, kept) do
    case read_journal(kept) do
      {:ok, %{staging: staging}} ->
        Techat.FileLock.held?(Path.join([dir, staging, ".lock"]))

      _ ->
        false
    end
  end

  # The plain names in a journal; one changed by hand moves nothing else.
  defp read_journal(kept) do
    path = Path.join(kept, @journal)

    with {:ok, text} <- File.read(path),
         {:ok, %{"staging" => staging, "out" => out, "in" => incoming}} <- Jason.decode(text),
         true <- is_list(out) and is_list(incoming),
         true <- Enum.all?([staging | out ++ incoming], &plain_name?/1) do
      {:ok, %{staging: staging, out: out, in: incoming}}
    else
      _ -> {:error, "#{path} cannot be read; what a restore replaced is in #{kept}"}
    end
  end

  defp plain_name?(name),
    do: is_binary(name) and Path.basename(name) == name and name not in ["", ".", ".."]

  # Every file moved out before the first one moved in, so for each name:
  # in `kept`, it had moved out, and whatever has its place is not it; not
  # in `kept` but listed as `out`, it never moved or is back already; and
  # otherwise it was not there before the restore.
  defp undo(dir, kept, aside, hook) do
    with {:ok, %{out: out, in: incoming}} <- read_journal(kept),
         :ok <-
           each(
             Enum.uniq(out ++ incoming ++ @sidecars),
             &put_back(&1, dir, kept, aside, out, hook)
           ),
         :ok <- remove_journal(kept) do
      # Gone when nothing was set aside.
      File.rmdir(kept)
      {:ok, File.dir?(aside)}
    end
  end

  defp put_back(name, dir, kept, aside, out, hook) do
    here = Path.join(dir, name)
    saved = Path.join(kept, name)

    cond do
      exists?(saved) ->
        with :ok <- set_aside(here, aside, name, hook), do: move(saved, here, hook)

      name in out ->
        :ok

      true ->
        set_aside(here, aside, name, hook)
    end
  end

  defp set_aside(path, aside, name, hook) do
    if exists?(path) do
      with :ok <- File.mkdir_p(aside), do: move(path, Path.join(aside, name), hook)
    else
      :ok
    end
  end

  defp move(from, to, hook) do
    case File.rename(from, to) do
      :ok -> hook.(to) && :ok
      {:error, reason} -> {:error, "#{from} could not be moved back to #{to} (#{reason})"}
    end
  end

  defp remove_journal(kept) do
    case File.rm(Path.join(kept, @journal)) do
      :ok ->
        :ok

      {:error, reason} ->
        {:error, "#{Path.join(kept, @journal)} could not be removed (#{reason})"}
    end
  end

  defp each(list, fun) do
    Enum.reduce_while(list, :ok, fn item, :ok ->
      case fun.(item) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp exists?(path), do: match?({:ok, _}, File.lstat(path))
end
