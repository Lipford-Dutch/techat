defmodule Techat.Backup do
  @moduledoc """
  Backup and restore of a data folder, for `mix techat.backup`,
  `mix techat.restore` and `techatctl` (`Techat.Release`).

  A backup is one `.tar.gz` (`Techat.Backup.Archive`) holding a consistent
  copy of the database made while the app runs, the uploaded files that
  copy names, the push keys and the generated secret, with a manifest of
  counts and checksums (`Techat.Backup.Manifest`). The upload temp folder is
  never in one.

  Both work in a private staging folder inside the data folder
  (`Techat.Backup.Staging`), removed when they end and, if they were killed,
  by the next backup, restore or server start. A restore checks and
  migrates everything there first and only then swaps it in by renames, so
  a restore that fails at any step leaves the data folder as it was.

  A restore has the data folder to itself from start to end: it holds the
  server's lock (`Techat.ServingLock`) and one shared by all else that opens
  the database, a backup included (`Techat.RestoreLock`). One killed during
  those renames leaves a folder that is neither the old data nor the new: no
  server and no command that opens the database starts on it
  (`unfinished_restore/1`) until `undo/2`, a backup or another restore has
  put it back (`Techat.Backup.Swap`).
  """

  alias Techat.Backup.{Archive, Database, Manifest, Parts, Staging, Swap}

  @db "techat.db"
  # Kept as they are when an archive does not hold them.
  @optional ~w(push_keys.json secret_key_base)
  @partial ~r/\A\.techat-backup-([0-9a-f]{16})\.partial\z/

  @doc """
  Writes a backup of the data folder `dir` to `target`, a new file, or
  to standard output when `target` is `:stdout`. The database is copied
  first, and then exactly the uploaded files that copy names: a file
  removed in between is listed as missing in the manifest, and a file with
  no row in the copy is left out.

  Returns `{:ok, %{manifest: manifest, swept: names, undone: messages}}` or
  `{:error, reason}`; `swept` names stale staging folders it removed first,
  `undone` says what it did about a restore that was killed part way. The
  reason is `:not_read` when whatever reads standard output ended first.
  """
  def create(dir, target, opts \\ []) do
    target = if target == :stdout, do: :stdout, else: Path.expand(target)
    db = Path.join(dir, @db)

    with {:ok, undone} <- undo_interrupted(dir),
         {:ok, result} <-
           Techat.RestoreLock.sharing(dir, fn ->
             create_after_sweep(dir, db, target, Staging.sweep(dir), opts)
           end) do
      {:ok, Map.put(result, :undone, undone)}
    end
  end

  defp create_after_sweep(dir, db, target, swept, opts) do
    cond do
      target != :stdout and File.exists?(target) ->
        {:error, "#{target} already exists; give a new file name"}

      target != :stdout and not File.dir?(Path.dirname(target)) ->
        {:error, "the folder #{Path.dirname(target)} does not exist"}

      not File.regular?(db) ->
        {:error, "there is no database in #{dir} to back up"}

      true ->
        with {:ok, staging} <- Staging.open(dir, :backup) do
          try do
            with {:ok, manifest} <- write_backup(dir, db, staging, target, opts) do
              {:ok, %{manifest: manifest, swept: swept}}
            end
          after
            Staging.close(staging)
          end
        end
    end
  end

  defp write_backup(dir, db, staging, target, opts) do
    copy = Staging.private_file(staging, @db)

    with :ok <- Database.snapshot(db, copy) do
      if hook = opts[:after_snapshot], do: hook.(staging.path)

      {uploads, missing} = uploads_named(dir, Database.upload_names(copy))

      files =
        [{@db, copy}] ++
          uploads ++
          for name <- @optional,
              File.regular?(Path.join(dir, name)),
              do: {name, Path.join(dir, name)}

      manifest =
        Manifest.build(files, Database.counts(copy), Database.schema_version(copy), missing)

      manifest_path = Staging.private_file(staging, "manifest.json")
      File.write!(manifest_path, Jason.encode_to_iodata!(manifest, pretty: true))
      archive = Staging.private_file(staging, "backup.tar.gz")

      with :ok <- Archive.write(archive, [{"manifest.json", manifest_path} | files]),
           :ok <- deliver(archive, target, staging) do
        {:ok, manifest}
      end
    end
  end

  # The files the copied database names that are still there, and the
  # names of those already gone.
  defp uploads_named(dir, stored_names) do
    {present, missing} =
      stored_names
      |> Enum.map(&("uploads/" <> &1))
      |> Enum.filter(&Archive.allowed?/1)
      |> Enum.split_with(&File.regular?(Path.join(dir, &1)))

    {Enum.map(present, &{&1, Path.join(dir, &1)}), missing}
  end

  defp deliver(archive, :stdout, _staging) do
    case standard_output() do
      {:ok, out} ->
        try do
          write_out(archive, out)
        after
          File.close(out)
        end

      # Such as a file the user may not write, or on Linux a socket.
      {:error, reason} ->
        {:error, "standard output could not be opened (#{reason}); give a file name instead"}
    end
  end

  # A hard link puts the finished file in place in one step and never
  # replaces a file already there. Across file systems it is copied to a
  # private partial file beside the target first.
  defp deliver(archive, target, staging) do
    case File.ln(archive, target) do
      :ok ->
        :ok

      {:error, :eexist} ->
        {:error, "#{target} already exists; give a new file name"}

      {:error, _cross_device} ->
        sweep_partials(Path.dirname(target), Path.dirname(staging.path))
        hex = staging.path |> Path.basename() |> String.replace_prefix(".backup-", "")
        partial = Path.join(Path.dirname(target), ".techat-backup-#{hex}.partial")

        try do
          with :ok <- File.write(partial, "", [:exclusive]),
               :ok <- File.chmod(partial, 0o600),
               {:ok, _} <- File.copy(archive, partial),
               :ok <- link_or_rename(partial, target) do
            :ok
          else
            {:error, :eexist} -> {:error, "#{target} already exists; give a new file name"}
            {:error, reason} -> {:error, "#{target} could not be written (#{reason})"}
          end
        after
          File.rm(partial)
        end
    end
  end

  # A file is written as the shell opened it: after what `>>` found in it, and
  # sharing its position with whatever else goes there. On Linux, opening it by
  # name would begin it anew. That is right for everything else: on Linux a pipe
  # opened by name waits for a slow reader, also when the one given does not.
  # macOS gives the same one again, and a write it does not take is an error.
  #
  # The function is not documented; this is as in Erlang 29.1.3, whose own
  # `application_controller` calls it. A port on descriptor 1 is documented, but
  # does not tell when the last of what it was given could not be written.
  defp standard_output do
    if File.regular?("/dev/stdout"),
      do: :prim_file.file_desc_to_ref(1, [:write, :binary, :raw]),
      else: File.open("/dev/stdout", [:write, :binary, :raw])
  end

  # `IO.binwrite/2` raises what `:file.write/2` returns.
  defp write_out(archive, out) do
    archive
    |> File.stream!(65_536)
    |> Enum.reduce_while(:ok, fn part, :ok ->
      case :file.write(out, part) do
        :ok ->
          {:cont, :ok}

        {:error, :epipe} ->
          {:halt, {:error, :not_read}}

        {:error, :ebadf} ->
          {:halt, {:error, "standard output is open for reading only; give a file name instead"}}

        {:error, reason} ->
          {:halt, {:error, "standard output could not be written (#{reason})"}}
      end
    end)
  end

  defp link_or_rename(partial, target) do
    case File.ln(partial, target) do
      :ok ->
        :ok

      {:error, :eexist} ->
        {:error, :eexist}

      {:error, _no_links} ->
        if File.exists?(target), do: {:error, :eexist}, else: File.rename(partial, target)
    end
  end

  # Partial files a killed backup left beside its target: their staging
  # folder in the data folder is gone or no longer held.
  defp sweep_partials(target_dir, data_dir) do
    for name <- File.ls!(target_dir), [_, hex] <- [Regex.run(@partial, name)] do
      lock = Path.join([data_dir, ".backup-" <> hex, ".lock"])
      if not Techat.FileLock.held?(lock), do: File.rm(Path.join(target_dir, name))
    end
  end

  @doc """
  Restores a backup into the data folder `dir`, from the file `source` or
  from standard input when `source` is `:stdin`.

  Refuses, changing nothing, when a server is using the folder; when the
  archive is not a whole techat backup (a path outside the folder, a link,
  a file that fails its checksum, a database that is damaged, not techat's
  or from a newer techat); and when the folder already holds data unless
  `force: true`. Everything is checked and the database migrated in the
  staging folder first; then what it replaces moves, not deleted, into
  `before-restore-<time>/` in the folder, and the restored files move in.
  The restored database has outbound webhooks and push paused
  (`Techat.Instance.pause_outbound/1`) unless `keep_connections: true`.
  A file with more than one backup in it (`Techat.Backup.Parts`) is refused
  unless `backup: n` says which.
  Restored files are readable by their owner only, whatever modes the
  archive gave them.

  Returns `{:ok, summary}` or `{:error, reason}`.
  """
  def restore(source, dir, opts \\ []) do
    File.mkdir_p!(dir)
    alone(dir, "restore", fn -> restore_alone(source, dir, opts) end)
  end

  defp restore_alone(source, dir, opts) do
    with {:ok, undone} <- undo_or_replace(dir, opts[:force]),
         swept = Staging.sweep(dir),
         {:ok, staging} <- Staging.open(dir, :restore) do
      try do
        with {:ok, file} <- fetch(source, staging, opts),
             {:ok, archive, note} <- choose(file, staging, opts[:backup]),
             {:ok, names, bytes} <- Archive.entries(archive),
             :ok <- empty_or_forced(dir, opts[:force]),
             :ok <- fits(bytes, dir, opts),
             new = Path.join(staging.path, "new"),
             :ok <- File.mkdir(new),
             :ok <- Archive.unpack(archive, new, bytes),
             :ok <- private_plain_files(new),
             {:ok, manifest} <- verify(new, names),
             {:ok, ran, indexed} <- migrate(Path.join(new, @db)),
             {:ok, paused} <- pause_outbound(Path.join(new, @db), opts),
             _ = note && IO.puts(:stderr, note),
             {:ok, kept} <- swap(dir, staging, new, names, opts) do
          Swap.retire(dir)

          {:ok,
           %{
             manifest: manifest,
             kept: kept,
             swept: swept,
             undone: undone,
             migrations_run: ran,
             messages_indexed: indexed,
             outbound_paused: paused
           }}
        end
      after
        Staging.close(staging)
      end
    end
  end

  # One cut short that cannot be undone is in nobody's way when `--force`
  # replaces what the folder holds: until this restore is done, the folder
  # still says that it is not complete.
  defp undo_or_replace(dir, force) do
    case Swap.undo_interrupted(dir) do
      {:error, reason} when force == true ->
        if Swap.in_use?(dir, Swap.interrupted(dir)), do: {:error, reason}, else: {:ok, []}

      result ->
        result
    end
  end

  @doc """
  Puts the data folder `dir` back as it was before a restore that was cut
  short while it moved files. Returns `{:ok, messages}`, a sentence for each
  it found and none when there was nothing to undo, or `{:error, reason}`.
  Can be cut short itself, and run again.
  """
  def undo(dir, opts \\ []),
    do: alone(dir, "undo the restore", fn -> Swap.undo_interrupted(dir, opts) end)

  @doc """
  `:ok`, or `{:error, sentence}` when the data folder `dir` is not to be
  opened: a restore is running on it, or one was cut short while it moved
  files. The sentence says what to do.
  """
  def unfinished_restore(dir) do
    found = Swap.interrupted(dir)
    lock = Techat.RestoreLock.state(dir)

    cond do
      match?({:error, _}, lock) ->
        {:error,
         "#{elem(lock, 1)}, so techat cannot tell whether a restore is running and nothing " <>
           "was started. Put that right, then try again."}

      lock == :held or Swap.in_use?(dir, found) ->
        {:error,
         "A restore is running on the data folder #{dir}. Wait until it has finished, then try again."}

      found == [] ->
        :ok

      true ->
        {:error,
         "A restore was cut short while it moved files, so the data folder #{dir} is not complete " <>
           "and nothing was started on it. Run `techatctl restore --undo` to put it back as it was " <>
           "before that restore, then try again."}
    end
  end

  # Runs `fun` with the data folder to itself: no server and no command that
  # opens the database is running, nor another restore, and none starts.
  defp alone(dir, what, fun) do
    with {:ok, restoring} <- Techat.RestoreLock.take(dir) do
      try do
        case Techat.ServingLock.take(dir) do
          {:ok, serving} ->
            try do
              fun.()
            after
              Techat.FileLock.release(serving)
            end

          {:error, :busy} ->
            {:error, "techat is running on #{dir}; stop it first, then #{what}"}

          {:error, :unseen} ->
            {:error,
             "a program that is paused or hung is holding #{Techat.ServingLock.path(dir)}; " <>
               "end that program, then #{what}"}

          {:error, sentence} ->
            {:error, "#{sentence}. Nothing was changed; put that right, then #{what}"}
        end
      after
        Techat.FileLock.release(restoring)
      end
    end
  end

  # Takes the locks only when there is something to undo: a backup must not
  # be the reason a server cannot start.
  defp undo_interrupted(dir),
    do: if(Swap.interrupted(dir) == [], do: {:ok, []}, else: undo(dir))

  # At most one byte past the ceiling is read: an archive larger than what
  # a restore may unpack must not fill the disk on its way in.
  defp fetch(:stdin, staging, opts) do
    file = Staging.private_file(staging, "backup.tar.gz")
    ceiling = opts[:max_bytes] || max_restore_bytes()

    case copy_waiting(opts[:stdin] || "/dev/stdin", file, ceiling + 1) do
      {:ok, bytes} when bytes > ceiling ->
        {:error, "standard input holds more than the #{gb(ceiling)} TECHAT_MAX_RESTORE_GB allows"}

      {:ok, bytes} when bytes > 0 ->
        {:ok, file}

      {:ok, 0} ->
        {:error, "nothing arrived on standard input"}

      {:error, reason} ->
        {:error, disk_full(reason, staging) || "standard input could not be read (#{reason})"}
    end
  end

  defp fetch(path, _staging, _opts) do
    path = Path.expand(path)
    if File.regular?(path), do: {:ok, path}, else: {:error, "#{path} is not a file"}
  end

  # Of a file with more than one backup, the one asked for. None is chosen for
  # the person: only they know which one they want. With it, what to say before
  # it is restored, or nil.
  defp choose(file, staging, number) do
    {parts, rest} = Parts.list(file)

    cond do
      # Nothing to choose from, or not a backup at all: that is said where the
      # file is read.
      number in [nil, 1] and match?([_], parts) and rest == :end ->
        {:ok, file, nil}

      # One with a damaged end can be whole in what counts: its files, which are
      # checked. Whether more backups follow cannot be seen then.
      number in [nil, 1] and parts == [] ->
        {:ok, file,
         "The end of this backup is damaged, so whatever the file holds after it cannot be " <>
           "told apart from a file somebody posted and is not offered."}

      parts == [] ->
        {:error,
         "there is no backup #{number} to restore in this file: it does not begin with a backup, " <>
           "or with one that is damaged"}

      number == nil ->
        {:error,
         "this file holds #{listed(parts)}.#{no_more(parts, rest)} Choose one with --backup, " <>
           "for example --backup #{length(parts)}#{if match?([_, _ | _], parts), do: " for the last"}"}

      part = Enum.at(parts, number - 1) ->
        copy_out(file, part, staging)

      true ->
        reason = "there is no backup #{number} to restore in this file. It holds #{listed(parts)}"
        {:error, String.trim_trailing("#{reason}.#{no_more(parts, rest)}", ".")}
    end
  end

  defp copy_out(file, part, staging) do
    archive = Staging.private_file(staging, "chosen.tar.gz")

    case Parts.copy(file, part, archive) do
      :ok ->
        # What came from a pipe is in the way now; a file stays as it was.
        if Path.dirname(file) == staging.path, do: File.rm!(file)
        {:ok, archive, nil}

      {:error, reason} ->
        {:error,
         disk_full(reason, staging) ||
           "the backup could not be copied out of the file (#{reason})"}
    end
  end

  # All of a few; the first and the last five of many.
  defp listed(parts) do
    lines = for {part, n} <- Enum.with_index(parts, 1), do: "#{n} from #{made_at(part.made_at)}"

    shown =
      case length(lines) - 6 do
        more when more > 0 -> [hd(lines), "…"] ++ Enum.take(lines, -5)
        _ -> lines
      end

    many =
      if match?([_], parts),
        do: "1 whole backup",
        else: "#{length(parts)} backups, one after the other"

    "#{many}: #{Enum.join(shown, ", ")} (UTC)"
  end

  defp no_more(_parts, :end), do: ""

  defp no_more(parts, :damaged) do
    " After backup #{length(parts)} the file is damaged. What follows cannot be told apart " <>
      "from a file somebody posted, so it is not offered."
  end

  defp no_more(parts, :more), do: " Only the first #{length(parts)} are looked at."

  defp made_at(text) do
    case text && DateTime.from_iso8601(text) do
      {:ok, at, _} -> Calendar.strftime(at, "%Y-%m-%d %H:%M")
      _ -> "an unknown time"
    end
  end

  defp disk_full(reason, staging) when reason in [:enospc, :edquot] do
    "the disk that holds #{Path.dirname(staging.path)} is full. Free some space, then try again"
  end

  defp disk_full(_reason, _staging), do: nil

  # Like `File.copy/3`, for input that may not have come yet. `File.copy/3`
  # reads in the VM's one file server, and a process that reads by itself
  # cannot be killed until something arrives. So another process reads, with
  # files of its own: ending a restore that waits works at once, and what the
  # folder holds can still be looked at (`Techat.Release.stoppable/1`).
  defp copy_waiting(source, target, max) do
    {_, ref} =
      spawn_monitor(fn ->
        copied =
          with {:ok, from} <- File.open(source, [:read, :raw, :binary]),
               {:ok, to} <- File.open(target, [:write, :raw, :binary]),
               {:ok, bytes} <- File.copy(from, to, max),
               :ok <- File.close(to),
               do: {:ok, bytes}

        exit({:copied, copied})
      end)

    receive do
      {:DOWN, ^ref, _, _, {:copied, copied}} -> copied
      {:DOWN, ^ref, _, _, reason} -> {:error, Exception.format_exit(reason)}
    end
  end

  # Room left free on the data folder's file system after a restore.
  @margin_bytes 256 * 1_000_000

  # What the archive's entries declare fits under the ceiling
  # (`TECHAT_MAX_RESTORE_GB`) and in the free space on the data folder's
  # file system less a margin, checked before anything is unpacked.
  defp fits(bytes, dir, opts) do
    ceiling = opts[:max_bytes] || max_restore_bytes()
    free = free_bytes(dir)

    cond do
      bytes > ceiling ->
        {:error,
         "it would unpack to #{gb(bytes)}, more than the #{gb(ceiling)} TECHAT_MAX_RESTORE_GB allows"}

      free != nil and bytes > free - @margin_bytes ->
        {:error,
         "it would unpack to #{gb(bytes)}, and #{dir} has only #{gb(free)} free; " <>
           "free some space (keep #{gb(@margin_bytes)} spare) and try again"}

      true ->
        :ok
    end
  end

  @doc "The most a restore may unpack, in bytes (`TECHAT_MAX_RESTORE_GB`)."
  def max_restore_bytes do
    Application.get_env(:techat, __MODULE__, [])
    |> Keyword.get(:max_restore_gb, 100)
    |> Kernel.*(1_000_000_000)
  end

  # Free bytes on the file system holding `dir`, from POSIX `df -Pk`; nil
  # when that cannot be read, and then only the ceiling applies.
  defp free_bytes(dir) do
    with {out, 0} <- System.cmd("df", ["-Pk", dir], stderr_to_stdout: true),
         [_header, line | _] <- String.split(out, "\n", trim: true),
         [_fs, _blocks, _used, avail | _] <- String.split(line),
         {kb, ""} <- Integer.parse(avail) do
      kb * 1024
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp gb(bytes) when bytes < 1_000_000_000, do: "#{div(bytes, 1_000_000)} MB"
  defp gb(bytes), do: "#{Float.round(bytes / 1_000_000_000, 1)} GB"

  defp empty_or_forced(_dir, true), do: :ok

  defp empty_or_forced(dir, _) do
    db = Path.join(dir, @db)
    has_db = File.regular?(db) and File.stat!(db).size > 0
    has_uploads = Techat.Data.find(dir, "uploads/*/*/*") != []

    if has_db or has_uploads,
      do: {:error, "#{dir} already holds data; pass --force to replace it (a copy is kept)"},
      else: :ok
  end

  # Every unpacked entry is a plain file or a folder, and each gets the
  # modes restore gives, never the archive's: 0600 files, 0700 folders.
  defp private_plain_files(path) do
    case File.lstat(path) do
      {:ok, %{type: :directory}} ->
        File.chmod!(path, 0o700)

        path
        |> File.ls!()
        |> Enum.reduce_while(:ok, fn name, :ok ->
          case private_plain_files(Path.join(path, name)) do
            :ok -> {:cont, :ok}
            error -> {:halt, error}
          end
        end)

      {:ok, %{type: :regular}} ->
        File.chmod!(path, 0o600)

      _ ->
        {:error, "it holds something other than plain files"}
    end
  end

  defp verify(new, names) do
    unpacked = List.delete(names, "manifest.json")

    with {:ok, manifest} <-
           Manifest.verify(File.read!(Path.join(new, "manifest.json")), new, unpacked),
         :ok <- Database.check_techat(Path.join(new, @db)) do
      {:ok, manifest}
    end
  end

  defp migrate(db) do
    Database.migrate(db)
  rescue
    error ->
      {:error, "its database could not be brought up to date (#{Exception.message(error)})"}
  end

  # A restored copy sends no outbound webhooks and no push notifications
  # until an owner resumes them (`Techat.Instance`), so a staging copy never
  # fires into sibling apps or onto the original's devices;
  # `keep_connections: true` leaves the restored setting as it was.
  defp pause_outbound(db, opts) do
    if opts[:keep_connections] == true, do: {:ok, false}, else: pause_restored(db)
  end

  defp pause_restored(db) do
    Database.with_repo(db, fn _pid ->
      Techat.Instance.pause_outbound("restore")
      Techat.Link.pause_restored()
      Techat.Repo.query!("PRAGMA wal_checkpoint(TRUNCATE)")
    end)

    {:ok, true}
  rescue
    error -> {:error, "outbound deliveries could not be paused (#{Exception.message(error)})"}
  end

  # Moves what the archive replaces out of the data folder, into
  # `before-restore-<time>/`, and the restored files in.
  defp swap(dir, staging, new, names, opts) do
    replaced =
      [@db, @db <> "-wal", @db <> "-shm", "uploads"] ++ Enum.filter(@optional, &(&1 in names))

    File.mkdir_p!(Path.join(new, "uploads"))
    File.chmod!(Path.join(new, "uploads"), 0o700)

    # The migrated copy holds everything in its main file (checkpointed in
    # `Database.migrate/1`); its write-ahead files, if any, stay behind.
    incoming =
      [@db, "uploads" | @optional]
      |> Enum.filter(&File.exists?(Path.join(new, &1)))

    out = Enum.filter(replaced, &File.exists?(Path.join(dir, &1)))
    Swap.run(dir, Path.basename(staging.path), new, out, incoming, opts)
  end
end
