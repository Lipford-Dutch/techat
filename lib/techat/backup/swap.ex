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
  @keys ~w(push_keys.json secret_key_base)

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

  @doc """
  True while one of those `interrupted/1` returned is still running, under
  techat 1.5.1 or older, which holds only its staging folder's lock.
  """
  def in_use?(dir, found) do
    Enum.any?(found, fn
      {:journal, kept} ->
        match?({:ok, _}, read_journal(kept)) and
          Techat.FileLock.held?(Path.join([dir, elem(read_journal(kept), 1).staging, ".lock"]))

      {:old, _} ->
        false
    end)
  end

  @doc """
  Forgets those that could not be undone, once a restore has replaced what
  the folder held. What they moved out stays where it is.
  """
  def retire(dir) do
    for found <- interrupted(dir) do
      case found do
        {:journal, kept} -> File.rename(Path.join(kept, @journal), Path.join(kept, "swap.json"))
        {:old, staging} -> File.rename(Path.join(staging, "old"), Path.join(dir, kept_name()))
      end
    end

    :ok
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

  defp resolve(dir, {:journal, kept} = found, hook) do
    if in_use?(dir, [found]) do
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

  # Version 1.0.0 wrote no journal, but moved the same names in the same
  # order, out into `old/` and then in from `new/`. So those two folders and
  # the backup's own list of files say how far it got: from them comes the
  # journal it would have written, and the rest is as above.
  defp resolve(dir, {:old, staging}, hook) do
    old = Path.join(staging, "old")
    kept = Path.join(dir, kept_name())

    with {:ok, out, incoming} <- moved_by_1_0(staging) do
      File.rm(Path.join(old, @journal <> ".partial"))

      write_journal!(
        old,
        Jason.encode!(%{"staging" => Path.basename(staging), "out" => out, "in" => incoming})
      )

      case File.rename(old, kept) do
        :ok ->
          resolve(dir, {:journal, kept}, hook)

        {:error, reason} ->
          {:error,
           "#{old} holds the data from before a restore and could not be moved (#{reason})"}
      end
    end
  end

  # Techat 1.0.0 moved these out, in this order, those that were there; then
  # it moved in the names a backup has. An open database's own files are
  # untouched only when nothing after them had moved.
  defp moved_by_1_0(staging) do
    old = Path.join(staging, "old")
    new = Path.join(staging, "new")

    with {:ok, text} <- File.read(Path.join(new, "manifest.json")),
         {:ok, %{"files" => files}} when is_list(files) <- Jason.decode(text) do
      names = for %{"path" => path} <- files, do: path
      archived = ["techat.db", "uploads" | Enum.filter(@keys, &(&1 in names))]
      incoming = Enum.reject(archived, &exists?(Path.join(new, &1)))
      out = File.ls!(old) -- [@journal, @journal <> ".partial"]

      untouched =
        if incoming == [] and out -- ["techat.db" | @sidecars] == [], do: @sidecars, else: []

      {:ok, Enum.uniq(out ++ untouched), incoming}
    else
      _ ->
        {:error,
         "a restore by techat 1.0.0 was cut short and #{staging} does not say how far it got. " <>
           "Nothing was deleted; restore a backup with `techatctl restore FILE --force`"}
    end
  end

  defp old_folders(dir) do
    for staging <- Techat.Backup.Staging.stale(dir),
        Techat.Backup.Staging.unfinished_1_0?(staging),
        do: staging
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
      _ ->
        {:error,
         "#{path} cannot be read; what a restore replaced is in #{kept}. " <>
           "Nothing was deleted; restore a backup with `techatctl restore FILE --force`"}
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
