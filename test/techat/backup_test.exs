defmodule Techat.BackupTest do
  # Each test works on its own data folder with its own database file (a
  # second repo, `Techat.Backup.Database.with_repo/2`), never the sandbox,
  # since a backup reads the file as another connection would.
  use ExUnit.Case

  alias Techat.Backup
  alias Techat.Backup.{Archive, Database, Staging, Swap}
  alias Techat.Repo

  setup do
    root =
      Path.join(System.tmp_dir!(), "techat-backup-test-#{System.unique_integer([:positive])}")

    dir = Path.join(root, "data")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(root) end)
    %{root: root, dir: dir, db: Path.join(dir, "techat.db")}
  end

  # A migrated data folder with an owner, a room, `count` messages and one
  # uploaded file with its row, written as plain rows (the context's
  # preloads run in other processes, which would not see this second repo).
  # Returns the owner's id, the room's id and the file's stored name.
  defp seed(%{dir: dir, db: db}, count \\ 3) do
    {:ok, _, _} = Database.migrate(db)

    {owner, room} =
      Database.with_repo(db, fn _ ->
        now = now()

        %{rows: [[owner]]} =
          Repo.query!(
            "INSERT INTO members (name, email, role, hashed_password, inserted_at, updated_at) " <>
              "VALUES ('Olive', 'olive@example.com', 'owner', 'x', ?1, ?1) RETURNING id",
            [now]
          )

        %{rows: [[room]]} =
          Repo.query!(
            "INSERT INTO rooms (name, slug, kind, inserted_at, updated_at) " <>
              "VALUES ('Plans', 'plans', 'open', ?1, ?1) RETURNING id",
            [now]
          )

        for n <- 1..count, do: post(owner, room, "before #{n}")
        {owner, room}
      end)

    name = "ab/cd/" <> String.duplicate("ab", 16)
    upload(ctx_dir: dir, db: db, owner: owner, name: name, bytes: "the uploaded bytes")
    File.write!(Path.join(dir, "secret_key_base"), "a secret")
    File.write!(Path.join(dir, "push_keys.json"), ~s({"public_key": "p", "private_key": "k"}))
    File.mkdir_p!(Path.join(dir, "tmp"))
    File.write!(Path.join([dir, "tmp", "half-uploaded"]), "never backed up")
    {owner, room, name}
  end

  defp now, do: DateTime.utc_now() |> DateTime.to_iso8601()

  # An upload's row and its file, as `Techat.Uploads` stores them.
  defp upload(ctx_dir: dir, db: db, owner: owner, name: name, bytes: bytes) do
    Database.with_repo(db, fn _ -> upload_row(owner, name) end)
    write_upload(dir, name, bytes)
  end

  defp upload_row(owner, name) do
    Repo.query!(
      "INSERT INTO uploads (stored_name, original_name, content_type, size, kind, uploader_id, inserted_at, updated_at) " <>
        "VALUES (?1, 'file.txt', 'text/plain', 1, 'attachment', ?2, ?3, ?3)",
      [name, owner, now()]
    )
  end

  defp write_upload(dir, name, bytes) do
    path = Path.join([dir, "uploads", name])
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, bytes)
  end

  defp post(owner, room, body) do
    Repo.query!(
      "INSERT INTO messages (room_id, author_id, body, body_html, inserted_at, updated_at) " <>
        "VALUES (?1, ?2, ?3, ?3, ?4, ?4)",
      [room, owner, body, now()]
    )
  end

  defp bodies(db) do
    Database.with_repo(db, fn _ ->
      Repo.query!("SELECT body FROM messages ORDER BY id").rows |> List.flatten()
    end)
  end

  defp mode(path), do: Bitwise.band(File.lstat!(path).mode, 0o7777)

  # Every path under `dir` with its type, mode and checksum: what must not
  # change when a restore is refused. Not the empty files whose locks servers,
  # restores and commands hold, made when they are not there.
  defp listing(dir) do
    Path.wildcard(Path.join(dir, "**"), match_dot: true)
    |> Kernel.--([Techat.ServingLock.path(dir), Techat.RestoreLock.path(dir)])
    |> Enum.sort()
    |> Enum.map(fn path ->
      stat = File.lstat!(path)
      sum = if stat.type == :regular, do: Techat.Backup.Manifest.sha256(path)
      {Path.relative_to(path, dir), stat.type, mode(path), sum}
    end)
  end

  test "backs up, changes data, restores and finds the earlier data, uploads included", ctx do
    {owner, room, name} = seed(ctx)
    archive = Path.join(ctx.root, "backup.tar.gz")

    assert {:ok, %{manifest: manifest, swept: []}} = Backup.create(ctx.dir, archive)
    assert %{"members" => 1, "messages" => 3, "rooms" => 2, "uploads" => 1} = manifest["counts"]
    assert manifest["missing"] == []
    assert manifest["schema_version"] == Database.latest_migration()
    assert mode(archive) == 0o600
    {:ok, entries, _bytes} = Archive.entries(archive)

    assert Enum.sort(entries) ==
             Enum.sort([
               "manifest.json",
               "techat.db",
               "uploads/" <> name,
               "secret_key_base",
               "push_keys.json"
             ])

    # Change everything after the backup.
    Database.with_repo(ctx.db, fn _ -> post(owner, room, "after") end)
    File.write!(Path.join([ctx.dir, "uploads", name]), "changed bytes")

    assert {:error, reason} = Backup.restore(archive, ctx.dir)
    assert reason =~ "already holds data; pass --force"
    assert "after" in bodies(ctx.db)

    assert {:ok, summary} = Backup.restore(archive, ctx.dir, force: true)
    assert bodies(ctx.db) == ["before 1", "before 2", "before 3"]
    assert File.read!(Path.join([ctx.dir, "uploads", name])) == "the uploaded bytes"
    assert File.read!(Path.join(ctx.dir, "secret_key_base")) == "a secret"
    assert File.read!(Path.join(ctx.dir, "push_keys.json")) =~ "private_key"

    for name <- ~w(techat.db secret_key_base push_keys.json),
        do: assert(mode(Path.join(ctx.dir, name)) == 0o600)

    # What it replaced is kept, not deleted, privately; no staging is left.
    assert summary.kept =~ "before-restore-"
    assert mode(summary.kept) == 0o700
    assert File.read!(Path.join([summary.kept, "uploads", name])) == "changed bytes"
    assert "after" in bodies(Path.join(summary.kept, "techat.db"))
    assert Path.wildcard(Path.join(ctx.dir, ".restore-*"), match_dot: true) == []
  end

  test "a thumbnail is backed up and restored with its upload (#102)", ctx do
    {_owner, _room, name} = seed(ctx)
    thumb = "cd/ef/" <> String.duplicate("cd", 16)

    Database.with_repo(ctx.db, fn _ ->
      Repo.query!(
        "UPDATE uploads SET thumbnail_name = ?1, thumbnail_status = 'made' WHERE stored_name = ?2",
        [thumb, name]
      )
    end)

    write_upload(ctx.dir, thumb, "the thumbnail")
    archive = Path.join(ctx.root, "backup.tar.gz")
    assert {:ok, %{manifest: manifest}} = Backup.create(ctx.dir, archive)
    assert manifest["missing"] == []
    {:ok, entries, _bytes} = Archive.entries(archive)
    assert ("uploads/" <> thumb) in entries

    File.rm!(Path.join([ctx.dir, "uploads", thumb]))
    assert {:ok, _} = Backup.restore(archive, ctx.dir, force: true)
    assert File.read!(Path.join([ctx.dir, "uploads", thumb])) == "the thumbnail"
  end

  test "restores into an empty folder without --force and keeps nothing", ctx do
    seed(ctx)
    archive = Path.join(ctx.root, "backup.tar.gz")
    {:ok, _} = Backup.create(ctx.dir, archive)
    empty = Path.join(ctx.root, "empty")

    assert {:ok, %{kept: nil, migrations_run: 0}} = Backup.restore(archive, empty)
    assert bodies(Path.join(empty, "techat.db")) == ["before 1", "before 2", "before 3"]
  end

  test "refuses to overwrite an existing backup file", ctx do
    seed(ctx)
    archive = Path.join(ctx.root, "backup.tar.gz")
    File.write!(archive, "mine")
    assert {:error, reason} = Backup.create(ctx.dir, archive)
    assert reason =~ "already exists"
    assert File.read!(archive) == "mine"
  end

  test "while a backup is written, everything it makes is private and in the data folder", ctx do
    seed(ctx)
    archive = Path.join(ctx.root, "backup.tar.gz")
    parent = self()

    hook = fn staging ->
      send(parent, {:staging, staging, mode(staging), mode(Path.join(staging, "techat.db"))})
    end

    assert {:ok, _} = Backup.create(ctx.dir, archive, after_snapshot: hook)
    assert_received {:staging, staging, 0o700, 0o600}
    assert Path.dirname(staging) == ctx.dir
    assert Path.basename(staging) =~ ~r/\A\.backup-[0-9a-f]{16}\z/
    # Removed when it ends; nothing left in the system's temp folder.
    refute File.exists?(staging)
    assert Path.wildcard(Path.join(ctx.root, ".*"), match_dot: true) == []
  end

  test "a staging folder left by a killed run is removed by the next run, which says so", ctx do
    seed(ctx)
    # A killed run leaves its folder and its lock file, which nobody holds.
    stale = Path.join(ctx.dir, ".restore-0123456789abcdef")
    File.mkdir_p!(stale)
    File.write!(Path.join(stale, ".lock"), "")
    File.write!(Path.join(stale, "techat.db"), "half a copy")
    # Not ours: never touched.
    File.mkdir_p!(Path.join(ctx.dir, ".restore-mine"))

    assert {:ok, %{swept: [".restore-0123456789abcdef"]}} =
             Backup.create(ctx.dir, Path.join(ctx.root, "b.tar.gz"))

    refute File.exists?(stale)
    assert File.dir?(Path.join(ctx.dir, ".restore-mine"))

    assert Staging.swept_message([".restore-0123456789abcdef"]) ==
             "Removed 1 working folder left by an interrupted backup or restore (.restore-0123456789abcdef)."

    # One in use (its lock held) is left alone.
    {:ok, live} = Staging.open(ctx.dir, :backup)
    assert Staging.sweep(ctx.dir) == []
    assert File.dir?(live.path)
    Staging.close(live)
  end

  describe "a restore killed while it moves files" do
    # What the data folder holds, apart from what a restore adds to it.
    defp data(dir) do
      dir
      |> listing()
      |> Enum.reject(fn {path, _, _, _} -> path =~ ~r/\A(\.restore|before-restore)-/ end)
      |> Enum.sort()
    end

    # Runs a restore in its own process and kills it after its nth rename;
    # nothing of it runs after that, as with a killed program. Returns
    # :killed, or :finished when there were fewer than n.
    defp kill_restore(archive, dir, n) do
      {pid, ref} =
        spawn_monitor(fn ->
          count = :counters.new(1, [])

          hook = fn _to ->
            :counters.add(count, 1, 1)

            if :counters.get(count, 1) == n, do: Process.exit(self(), :kill)
          end

          Backup.restore(archive, dir, force: true, after_rename: hook)
        end)

      receive do
        {:DOWN, ^ref, :process, ^pid, :killed} -> :killed
        {:DOWN, ^ref, :process, ^pid, :normal} -> :finished
      end
    end

    # A killed process's lock goes once its handle is collected; a killed
    # program's goes at once.
    defp wait_for_stale(dir, tries \\ 100) do
      :erlang.garbage_collect()

      if (Staging.stale(dir) == [] or Techat.RestoreLock.running?(dir) or
            Techat.ServingLock.held?(dir)) and tries > 0 do
        Process.sleep(20)
        wait_for_stale(dir, tries - 1)
      end
    end

    test "is undone whichever rename it got to", ctx do
      {owner, room, name} = seed(ctx)
      archive = Path.join(ctx.root, "backup.tar.gz")
      {:ok, _} = Backup.create(ctx.dir, archive)
      # Changed since, so the old data and the restored can be told apart.
      Database.with_repo(ctx.db, fn _ -> post(owner, room, "after") end)
      File.write!(Path.join([ctx.dir, "uploads", name]), "changed bytes")
      before = data(ctx.dir)

      kills =
        Enum.take_while(1..20, fn n ->
          killed? = kill_restore(archive, ctx.dir, n) == :killed

          if killed? do
            wait_for_stale(ctx.dir)
            # The sweep alone never removes what was replaced.
            assert [_] = Staging.sweep(ctx.dir)

            assert {:ok, [message]} = Swap.undo_interrupted(ctx.dir)
            assert message =~ "put back as it was"
            assert data(ctx.dir) == before, "killed after rename #{n}"
            assert Swap.undo_interrupted(ctx.dir) == {:ok, []}
          end

          killed?
        end)

      # Out: the database, the uploads and two keys; in: the same four.
      assert length(kills) == 8
    end

    test "into an empty folder is undone to an empty folder", ctx do
      seed(ctx)
      archive = Path.join(ctx.root, "backup.tar.gz")
      {:ok, _} = Backup.create(ctx.dir, archive)
      empty = Path.join(ctx.root, "empty")

      assert kill_restore(archive, empty, 2) == :killed
      assert File.exists?(Path.join(empty, "techat.db"))
      wait_for_stale(empty)
      assert {:ok, [_]} = Swap.undo_interrupted(empty)
      assert data(empty) == []
    end

    test "is undone by the next backup and the next restore, which say so", ctx do
      {owner, room, _name} = seed(ctx)
      archive = Path.join(ctx.root, "backup.tar.gz")
      {:ok, _} = Backup.create(ctx.dir, archive)
      Database.with_repo(ctx.db, fn _ -> post(owner, room, "after") end)

      # The database is moved out and none is in its place.
      assert kill_restore(archive, ctx.dir, 1) == :killed
      wait_for_stale(ctx.dir)
      refute File.exists?(ctx.db)
      second = Path.join(ctx.root, "second.tar.gz")
      assert {:ok, %{undone: [_], swept: [_]}} = Backup.create(ctx.dir, second)
      assert "after" in bodies(ctx.db)

      assert kill_restore(archive, ctx.dir, 5) == :killed
      wait_for_stale(ctx.dir)
      assert {:ok, %{undone: [_], kept: kept}} = Backup.restore(archive, ctx.dir, force: true)
      refute "after" in bodies(ctx.db)
      assert "after" in bodies(Path.join(kept, "techat.db"))
    end

    test "is left alone while it is still running", ctx do
      seed(ctx)
      archive = Path.join(ctx.root, "backup.tar.gz")
      {:ok, _} = Backup.create(ctx.dir, archive)

      second = Path.join(ctx.root, "second.tar.gz")
      steps = :counters.new(1, [])

      hook = fn _to ->
        :counters.add(steps, 1, 1)
        before = data(ctx.dir)
        assert {:error, "another restore is running" <> _} = Backup.undo(ctx.dir)
        assert {:error, "another restore is running" <> _} = Backup.restore(archive, ctx.dir)
        assert {:error, "another restore is running" <> _} = Backup.create(ctx.dir, second)
        assert {:error, "A restore is running" <> _} = Backup.unfinished_restore(ctx.dir)
        assert {:error, "a restore is running" <> _} = Techat.RestoreLock.share(ctx.dir)
        assert Staging.sweep(ctx.dir) == []
        # Nor does a server start, or get as far as making anything.
        assert {:error, {reason, _}} = start_supervised({Techat.ServingLock, dir: ctx.dir})
        assert reason =~ "a restore is running on the data folder"
        assert data(ctx.dir) == before
      end

      assert {:ok, _} = Backup.restore(archive, ctx.dir, force: true, after_rename: hook)
      assert :counters.get(steps, 1) == 8
      assert Backup.unfinished_restore(ctx.dir) == :ok
      refute Techat.ServingLock.held?(ctx.dir)
    end

    test "is seen in a data folder whose name reads as a pattern", ctx do
      seed(ctx)
      archive = Path.join(ctx.root, "backup.tar.gz")
      {:ok, _} = Backup.create(ctx.dir, archive)
      odd = Path.join(ctx.root, "chat [1] {a,b}*")
      assert kill_restore(archive, odd, 1) == :killed
      wait_for_stale(odd)
      assert {:error, "A restore was cut short" <> _} = Backup.unfinished_restore(odd)
      assert {:ok, [_]} = Backup.undo(odd)
      assert data(odd) == []
    end

    test "a database made meanwhile is set aside, not deleted", ctx do
      seed(ctx)
      archive = Path.join(ctx.root, "backup.tar.gz")
      {:ok, _} = Backup.create(ctx.dir, archive)
      before = data(ctx.dir)
      assert kill_restore(archive, ctx.dir, 4) == :killed
      wait_for_stale(ctx.dir)
      # As a command that opens the database would leave.
      File.write!(ctx.db, "a new one")
      File.write!(ctx.db <> "-wal", "its log")

      assert {:ok, [message]} = Swap.undo_interrupted(ctx.dir)
      assert data(ctx.dir) == before
      [aside] = Regex.run(~r{/\S+/unfinished-restore}, message)
      assert File.read!(Path.join(aside, "techat.db")) == "a new one"
      assert File.read!(Path.join(aside, "techat.db-wal")) == "its log"
    end

    test "with a journal that cannot be read, or names a path, touches nothing", ctx do
      seed(ctx)
      kept = Path.join(ctx.dir, "before-restore-20261210T000000Z-00000000")
      File.mkdir_p!(kept)

      for journal <- ["half a jour", ~s({"staging": ".restore-x", "out": ["../evil"], "in": []})] do
        File.write!(Path.join(kept, ".swap.json"), journal)
        before = listing(ctx.dir)
        assert {:error, reason} = Swap.undo_interrupted(ctx.dir)
        assert reason =~ "cannot be read; what a restore replaced is in #{kept}"
        assert listing(ctx.dir) == before
      end
    end

    test "by techat 1.5.1, still running, is seen by the lock it holds", ctx do
      seed(ctx)
      staging = Path.join(ctx.dir, ".restore-0123456789abcdef")
      kept = Path.join(ctx.dir, "before-restore-20261210T000000Z-00000000")
      for dir <- [staging, kept], do: File.mkdir_p!(dir)
      journal = ~s({"staging": ".restore-0123456789abcdef", "out": [], "in": []})
      File.write!(Path.join(kept, ".swap.json"), journal)
      {:ok, lock} = Techat.FileLock.take(Path.join(staging, ".lock"))

      assert {:error, "A restore is running" <> _} = Backup.unfinished_restore(ctx.dir)
      assert {:error, "a restore is still moving files" <> _} = Backup.undo(ctx.dir)

      assert {:error, "a restore is still moving files" <> _} =
               Backup.restore("none", ctx.dir, force: true)

      Techat.FileLock.release(lock)
      assert {:error, "A restore was cut short" <> _} = Backup.unfinished_restore(ctx.dir)
    end
  end

  describe "a restore by techat 1.0.0, killed while it moved files" do
    # What 1.0.0 did: out into `old/`, in this order, then in from `new/`
    # beside it, with no journal. `:killed` after `n` moves, `:finished`
    # when there were fewer.
    defp restore_1_0(archive, dir, n) do
      staging = Path.join(dir, ".restore-0123456789abcdef")
      [new, old] = for name <- ["new", "old"], do: Path.join(staging, name)
      for path <- [new, old], do: File.mkdir_p!(path)
      File.write!(Path.join(staging, ".lock"), "")
      :ok = :erl_tar.extract(to_charlist(archive), [:compressed, cwd: to_charlist(new)])
      File.mkdir_p!(Path.join(new, "uploads"))
      keys = ["push_keys.json", "secret_key_base"]

      out =
        for name <- ["techat.db", "techat.db-wal", "techat.db-shm", "uploads" | keys],
            name not in keys or File.exists?(Path.join(new, name)),
            File.exists?(Path.join(dir, name)),
            do: {Path.join(dir, name), Path.join(old, name)}

      incoming =
        for name <- ["techat.db", "uploads" | keys],
            File.exists?(Path.join(new, name)),
            do: {Path.join(new, name), Path.join(dir, name)}

      moves = out ++ incoming
      for {from, to} <- Enum.take(moves, n), do: File.rename!(from, to)
      if n > length(moves), do: :finished, else: :killed
    end

    for {what, keys?, wal?} <- [
          {"with keys", true, false},
          {"without keys in the backup", false, false},
          {"with a database left open", true, true}
        ] do
      test "is refused at every move and put back exactly, #{what}", ctx do
        seed(ctx)
        archive = Path.join(ctx.root, "backup.tar.gz")
        keys = for name <- ["push_keys.json", "secret_key_base"], do: Path.join(ctx.dir, name)
        aside = for path <- keys, do: {path, File.read!(path)}
        for _ <- unquote(if keys?, do: [], else: [:once]), path <- keys, do: File.rm!(path)
        {:ok, _} = Backup.create(ctx.dir, archive)
        for {path, text} <- aside, do: File.write!(path, text <> " of now")
        File.write!(ctx.db, "the database of now")

        if unquote(wal?),
          do: for(end_ <- ["-wal", "-shm"], do: File.write!(ctx.db <> end_, "its " <> end_))

        before = data(ctx.dir)

        killed =
          Enum.take_while(1..20, fn n ->
            if restore_1_0(archive, ctx.dir, n) == :killed do
              assert {:error, "A restore was cut short" <> _} = Backup.unfinished_restore(ctx.dir)
              assert Staging.sweep(ctx.dir) == []
              assert {:ok, [message]} = Backup.undo(ctx.dir)
              assert message =~ "put back as it was"
              assert {n, data(ctx.dir)} == {n, before}
              assert Backup.unfinished_restore(ctx.dir) == :ok
              assert [_] = Staging.sweep(ctx.dir)
            end
          end)

        assert length(killed) ==
                 if(unquote(keys?), do: 8, else: 4) + if(unquote(wal?), do: 2, else: 0)
      end
    end

    test "into an empty folder: refused until nothing of it is left in place", ctx do
      seed(ctx)
      archive = Path.join(ctx.root, "backup.tar.gz")
      {:ok, _} = Backup.create(ctx.dir, archive)

      for n <- 1..3 do
        empty = Path.join(ctx.root, "empty#{n}")
        assert restore_1_0(archive, empty, n) == :killed
        assert {:error, "A restore was cut short" <> _} = Backup.unfinished_restore(empty)
        assert Staging.sweep(empty) == []
        assert {:ok, [_]} = Backup.undo(empty)
        assert data(empty) == []
      end

      # All of it in place: only the working folder is left to remove.
      whole = Path.join(ctx.root, "whole")
      restore_1_0(archive, whole, 4)
      assert Backup.unfinished_restore(whole) == :ok
      assert [_] = Staging.sweep(whole)
      assert length(bodies(Path.join(whole, "techat.db"))) == 3
    end

    test "that does not say how far it got is refused until a backup is restored", ctx do
      seed(ctx)
      archive = Path.join(ctx.root, "backup.tar.gz")
      {:ok, _} = Backup.create(ctx.dir, archive)
      restore_1_0(archive, ctx.dir, 1)
      File.rm!(Path.join(ctx.dir, ".restore-0123456789abcdef/new/manifest.json"))
      before = listing(ctx.dir)

      for refused <- [Backup.undo(ctx.dir), Backup.restore(archive, ctx.dir)] do
        assert {:error, reason} = refused

        assert reason =~
                 "Nothing was deleted; restore a backup with `techatctl restore FILE --force`"
      end

      # One that fails leaves it refused, as it was.
      assert {:error, _} = Backup.restore(Path.join(ctx.root, "none"), ctx.dir, force: true)
      assert listing(ctx.dir) == before
      assert {:error, _} = Backup.unfinished_restore(ctx.dir)

      assert {:ok, _} = Backup.restore(archive, ctx.dir, force: true)
      assert Backup.unfinished_restore(ctx.dir) == :ok
      assert length(bodies(ctx.db)) == 3
      # What it had moved out is still there.
      assert [_] = Path.wildcard(Path.join(ctx.dir, "before-restore-*/techat.db"))
    end
  end

  test "a rename that fails leaves the data folder as it was", ctx do
    File.write!(ctx.db, "live")
    File.mkdir_p!(Path.join(ctx.dir, "uploads"))
    new = Path.join(ctx.root, "new")
    File.mkdir_p!(new)
    File.write!(Path.join(new, "techat.db"), "restored")
    before = listing(ctx.dir)

    # "uploads" is not there to move in.
    assert {:error, reason} =
             Swap.run(ctx.dir, ".restore-x", new, ["techat.db", "uploads"], [
               "techat.db",
               "uploads"
             ])

    assert reason =~ "the data folder is unchanged"
    assert listing(ctx.dir) == before
    assert File.read!(Path.join(new, "techat.db")) == "restored"
  end

  test "from standard input, reading stops at the ceiling", ctx do
    seed(ctx)
    archive = Path.join(ctx.root, "backup.tar.gz")
    {:ok, _} = Backup.create(ctx.dir, archive)
    target = Path.join(ctx.root, "target")

    # A stream with no end: read whole, it would fill the disk.
    assert {:error, reason} =
             Backup.restore(:stdin, target, stdin: "/dev/zero", max_bytes: 5_000_000)

    assert reason == "standard input holds more than the 5 MB TECHAT_MAX_RESTORE_GB allows"
    assert File.ls!(target) -- ["serving.lock", "restore.lock"] == []

    assert {:error, "nothing arrived on standard input"} =
             Backup.restore(:stdin, target, stdin: "/dev/null")

    assert {:ok, _} = Backup.restore(:stdin, target, stdin: archive)
    assert bodies(Path.join(target, "techat.db")) == ["before 1", "before 2", "before 3"]
  end

  test "refuses while a server is using the data folder, and again once it stops", ctx do
    seed(ctx)
    archive = Path.join(ctx.root, "backup.tar.gz")
    {:ok, _} = Backup.create(ctx.dir, archive)
    refute Techat.ServingLock.held?(ctx.dir)

    lock = start_supervised!({Techat.ServingLock, dir: ctx.dir})
    assert Techat.ServingLock.held?(ctx.dir)
    assert {:error, reason} = Backup.restore(archive, ctx.dir, force: true)
    assert reason =~ "techat is running on #{ctx.dir}; stop it first"

    # A second server on the same folder is refused too.
    assert {:error, _} = start_supervised({Techat.ServingLock, dir: ctx.dir}, id: :second)

    # The lock goes when the server stops. (When its operating system
    # process ends, however it ends, the system drops the lock itself;
    # scripts/docker-check.sh restores after stopping the container.)
    assert is_pid(lock)
    stop_supervised!(Techat.ServingLock)
    refute Techat.ServingLock.held?(ctx.dir)
    assert {:ok, _} = Backup.restore(archive, ctx.dir, force: true)
  end

  # What `backup - >>file` leaves when it is run more than once.
  describe "a file with more than one backup" do
    setup ctx do
      {owner, _room, _name} = seed(ctx)

      # Each with other data, and more of it than is read at once.
      backups =
        for day <- ["day one", "day two", "day three"] do
          File.write!(Path.join(ctx.dir, "secret_key_base"), day)
          File.write!(Path.join(ctx.dir, "push_keys.json"), :crypto.strong_rand_bytes(200_000))
          archive = Path.join(ctx.root, "#{day}.tar.gz")
          {:ok, _} = Backup.create(ctx.dir, archive)
          File.read!(archive)
        end

      %{owner: owner, backups: backups, all: Path.join(ctx.root, "all.tar.gz")}
    end

    @posted "ab/cd/" <> String.duplicate("cd", 16)
    @at "20\\d\\d-\\d\\d-\\d\\d \\d\\d:\\d\\d"

    defp day(dir), do: File.read!(Path.join(dir, "secret_key_base"))

    test "is refused with a list, and --backup says which", ctx do
      said = "Backed up 1 member, 1 room, 3 messages and 1 upload to standard output.\n"

      for between <- ["", said] do
        File.write!(ctx.all, Enum.map(ctx.backups, &[&1, between]))

        assert {:error, reason} = Backup.restore(ctx.all, ctx.dir, force: true)

        assert reason =~
                 ~r/\Athis file holds 3 backups, one after the other: 1 from #{@at}, 2 from #{@at}, 3 from #{@at} \(UTC\)\. Choose one with --backup, for example --backup 3 for the last\z/

        assert day(ctx.dir) == "day three"

        for {want, n} <- Enum.with_index(["day one", "day two", "day three"], 1) do
          target = Path.join(ctx.root, "to-#{n}-#{byte_size(between)}")
          assert {:ok, _} = Backup.restore(ctx.all, target, backup: n)
          assert day(target) == want
          # The copy it made is gone.
          assert Archive.entries(ctx.all) |> elem(0) == :ok
          assert Path.wildcard(Path.join(target, ".restore-*"), match_dot: true) == []
        end
      end

      assert {:error, "there is no backup 4 to restore in this file. It holds 3 backups" <> _} =
               Backup.restore(ctx.all, ctx.dir, force: true, backup: 4)
    end

    test "is read from a pipe too, with the other options beside it", ctx do
      File.write!(ctx.all, ctx.backups)

      assert {:error, "this file holds 3 backups" <> _} =
               Backup.restore(:stdin, ctx.dir, stdin: ctx.all, force: true)

      assert {:ok, summary} =
               Backup.restore(:stdin, ctx.dir,
                 stdin: ctx.all,
                 force: true,
                 keep_connections: true,
                 backup: 2
               )

      refute summary.outbound_paused
      assert day(ctx.dir) == "day two"
      assert {:ok, []} = Backup.undo(ctx.dir)
    end

    @no_more "the file is damaged. What follows cannot be told apart from a file " <>
               "somebody posted, so it is not offered."

    # Every `--backup` but the ones in `offered` is refused, and so is none.
    defp only(ctx, bytes, offered) do
      File.write!(ctx.all, bytes)
      File.write!(Path.join(ctx.dir, "secret_key_base"), "now")

      for n <- [nil | [1, 2, 3, 4, 12, 13]] -- offered do
        assert {:error, reason} = Backup.restore(ctx.all, ctx.dir, force: true, backup: n)
        assert day(ctx.dir) == "now"
        reason
      end
    end

    test "nothing is offered from where the file is damaged", ctx do
      [one, two, three] = ctx.backups
      cut = binary_part(two, 0, 100_000)

      for rest <- [[cut], [cut, three], ["\0\n", two], ["no end of line", two, three]] do
        [reason | others] = only(ctx, [one | rest], [1])

        assert reason =~
                 ~r/\Athis file holds 1 whole backup: 1 from #{@at} \(UTC\)\. After backup 1 #{@no_more} Choose one with --backup, for example --backup 1\z/

        for said <- others do
          assert said =~ ~r/\Athere is no backup \d+ to restore in this file\. It holds 1 whole/
          assert said =~ "After backup 1 " <> String.trim_trailing(@no_more, ".")
        end

        assert {:ok, _} = Backup.restore(ctx.all, ctx.dir, force: true, backup: 1)
        assert day(ctx.dir) == "day one"
      end

      [reason | _] = only(ctx, [one, two, cut, three], [1, 2])
      assert reason =~ "holds 2 backups, one after the other: 1 from "

      assert reason =~
               "After backup 2 #{@no_more} Choose one with --backup, for example --backup 2"

      # And nothing at all when it is the first.
      only(ctx, [cut, three], [])
      only(ctx, ["a line\n", one, two], [])
    end

    # What cannot be packed any smaller stands in an archive as it is, in pieces.
    # Here the whole archive does, so the posted backup is found in one piece.
    test "nothing that stands inside a damaged backup is offered", ctx do
      small = Path.join(ctx.root, "small")
      File.mkdir_p!(small)
      {:ok, _, _} = Database.migrate(Path.join(small, "techat.db"))
      File.write!(Path.join(small, "secret_key_base"), "posted")
      {:ok, _} = Backup.create(small, small <> ".tar.gz")
      posted = File.read!(small <> ".tar.gz")

      bytes = for n <- 1..12, do: [:crypto.strong_rand_bytes(20_000 + n * 1_000), posted]
      upload(ctx_dir: ctx.dir, db: ctx.db, owner: ctx.owner, name: @posted, bytes: bytes)
      {:ok, _} = Backup.create(ctx.dir, ctx.all)

      as_it_is = fn tar ->
        z = :zlib.open()
        :ok = :zlib.deflateInit(z, :none, :deflated, 31, 8, :default)
        IO.iodata_to_binary(:zlib.deflate(z, tar, :finish))
      end

      outer = ctx.all |> File.read!() |> :zlib.gunzip() |> as_it_is.()

      [{inside, _} | _] = :binary.matches(outer, posted)
      size = byte_size(outer)

      flip = fn at ->
        <<before::binary-size(^at), byte, rest::binary>> = outer
        [before, Bitwise.bxor(byte, 1), rest]
      end

      message = "Backed up 1 member, 1 room, 3 messages and 1 upload to standard output.\n"
      overwritten = [message, binary_part(outer, byte_size(message), size - byte_size(message))]

      damaged = [
        binary_part(outer, 0, size - 1_000),
        flip.(0),
        flip.(200),
        flip.(inside - 1),
        overwritten,
        # Its start is gone, up to the posted one or to just before it.
        [message, binary_part(outer, inside, size - inside)],
        [message, binary_part(outer, inside - 1, size - inside + 1)]
      ]

      [one | _] = ctx.backups

      for bytes <- damaged do
        only(ctx, bytes, [])
        only(ctx, [bytes, one], [])
      end

      # The last but one cannot be told from a backup that follows a message.
      for bytes <- List.delete_at(damaged, -2) do
        [reason | _] = only(ctx, [one, message, bytes], [1])
        assert reason =~ "holds 1 whole backup: 1 from "
        only(ctx, [one, bytes, one], [1])
      end

      # Its checksum alone is damaged. What it holds is checked too, so it can be
      # restored itself, and nothing else. That is said, and nothing changes in
      # what a file says that has only one.
      note =
        "The end of this backup is damaged, so whatever the file holds after it cannot be " <>
          "told apart from a file somebody posted and is not offered.\n"

      # The nothing that ends a tar is long here, so that what reads it is done
      # before it comes to the checksum.
      wrong_end = fn archive ->
        bytes = as_it_is.([:zlib.gunzip(archive), <<0::size(8 * 500_000)>>])
        size = byte_size(bytes) - 5
        <<before::binary-size(^size), byte, rest::binary>> = bytes
        [before, Bitwise.bxor(byte, 1), rest]
      end

      for {bytes, holds, said} <- [
            {[wrong_end.(outer), one], "day three", note},
            {[wrong_end.(one), message, outer], "day one", note},
            {wrong_end.(one), "day one", ""}
          ] do
        only(ctx, bytes, [nil, 1])

        for flags <- [[], [backup: 1]] do
          File.write!(Path.join(ctx.dir, "secret_key_base"), "now")

          assert ExUnit.CaptureIO.capture_io(:stderr, fn ->
                   assert {:ok, _} = Backup.restore(ctx.all, ctx.dir, [force: true] ++ flags)
                 end) == said

          assert day(ctx.dir) == holds
        end
      end

      # Whole, it counts as one, and the next is found.
      File.write!(ctx.all, [outer, message, one])

      assert {:error, "this file holds 2 backups" <> _} =
               Backup.restore(ctx.all, ctx.dir, force: true)

      assert {:ok, _} = Backup.restore(ctx.all, ctx.dir, force: true, backup: 2)
      assert day(ctx.dir) == "day one"
    end

    # A gzip stream ends with eight bytes: the checksum and the length of what it
    # holds. A field in its header may have any bytes, so also those, and after
    # them what looks like a backup.
    test "a backup ends where its stream does, not where the same bytes stand before", ctx do
      alias Techat.Backup.Parts
      [one | _] = ctx.backups

      # A small one, so that all of it is read at once.
      File.write!(Path.join(ctx.dir, "push_keys.json"), "{}")
      File.write!(Path.join(ctx.dir, "secret_key_base"), "small")
      small = Path.join(ctx.root, "small.tar.gz")
      {:ok, _} = Backup.create(ctx.dir, small)
      tar = small |> File.read!() |> :zlib.gunzip()

      # The same backup with bytes after its files, which nothing reads, as a
      # stream without its end, and that end.
      stream = fn more ->
        held = tar <> more
        z = :zlib.open()
        :ok = :zlib.deflateInit(z, :default, :deflated, -15, 8, :default)
        packed = :zlib.deflate(z, held, :finish)
        ending = <<:erlang.crc32(held)::little-32, byte_size(held)::little-32>>
        field = ending <> :zlib.gzip("manifest.json\0")
        header = <<0x1F, 0x8B, 8, 4, 0::48, byte_size(field)::little-16>>
        {IO.iodata_to_binary([header, field, packed]), ending}
      end

      {cut, ending} = stream.("")
      size = byte_size(cut) + 8
      assert size < 65_536
      File.write!(ctx.all, [cut, ending, one])
      assert {[%{at: 0, size: ^size}, %{at: ^size}], :end} = Parts.list(ctx.all)

      for {n, holds} <- [{1, "small"}, {2, "day one"}] do
        assert {:ok, _} = Backup.restore(ctx.all, ctx.dir, force: true, backup: n)
        assert day(ctx.dir) == holds
      end

      # Now without its end, and as long as what is read of a file at once: all
      # it holds has come out by then, and the stream has not ended.
      random = :crypto.strong_rand_bytes(65_536)

      cut =
        Enum.reduce_while(1..20, 65_536 - byte_size(cut), fn _, length ->
          {cut, _} = stream.(binary_part(random, 0, length))
          over = byte_size(cut) - 65_536
          if over == 0, do: {:halt, cut}, else: {:cont, length - over}
        end)

      assert byte_size(cut) == 65_536

      for more <- ["", one] do
        only(ctx, [cut, more], [nil, 1])
        assert Parts.list(ctx.all) == {[], :damaged}
      end
    end

    test "only lines of text may stand between two", ctx do
      [one, two, _] = ctx.backups
      alias Techat.Backup.Parts

      found = fn between ->
        File.write!(ctx.all, [one, between, two])
        {parts, rest} = Parts.list(ctx.all)
        {length(parts), rest}
      end

      line = &(String.duplicate("a", &1) <> "\n")

      for text <- [
            "",
            "\n",
            "\ta line – of UTF-8\r\n\nand another\n",
            line.(1_000),
            # 65,536 bytes.
            [List.duplicate(line.(999), 65), line.(535)]
          ],
          do: assert(found.(text) == {2, :end})

      for other <- [
            "no end of line",
            "a line\nno end of line",
            line.(1_001),
            [List.duplicate(line.(999), 65), line.(536)],
            "a\0b\n",
            "\e[1mbold\n",
            "a\rb\n",
            <<0x1F, 0x8B, ?\n>>,
            <<0xE9, ?\n>>,
            "\u0085\n"
          ],
          do: assert(found.(other) == {1, :damaged})
    end

    test "of very many, only the first are looked at", ctx do
      # The same one, so each ends as the next one does.
      tar = :zlib.gzip("manifest.json\0")
      File.write!(ctx.all, List.duplicate(tar, 10_002))
      assert {:error, reason} = Backup.restore(ctx.all, ctx.dir, force: true)
      assert reason =~ "holds 10000 backups"
      assert reason =~ "(UTC). Only the first 10000 are looked at. Choose one"

      # Many that begin like one and are none.
      File.write!(ctx.all, List.duplicate(<<0x1F, 0x8B, 8>>, 1_000_000))

      assert {:error, "it is not a techat backup" <> _} =
               Backup.restore(ctx.all, ctx.dir, force: true)
    end

    test "a backup somebody posted in the chat does not count", ctx do
      [one, two, _] = ctx.backups
      upload(ctx_dir: ctx.dir, db: ctx.db, owner: ctx.owner, name: @posted, bytes: two)

      # Such that the archive holds its first bytes as they are: random ones
      # around them cannot be packed any smaller, so they are not packed.
      {whole, posted} =
        Enum.find_value(0..20, fn n ->
          posted = :crypto.strong_rand_bytes(100_000 + n * 1_000) <> two
          write_upload(ctx.dir, @posted, posted)
          archive = Path.join(ctx.root, "with-one-inside-#{n}.tar.gz")
          {:ok, _} = Backup.create(ctx.dir, archive)
          whole = File.read!(archive)
          if :binary.match(whole, binary_part(two, 0, 1_000)) != :nomatch, do: {whole, posted}
        end)

      archive = Path.join(ctx.root, "with-one-inside.tar.gz")
      File.write!(archive, whole)
      target = Path.join(ctx.root, "target")
      assert {:ok, _} = Backup.restore(archive, target, [])
      assert File.read!(Path.join([target, "uploads", @posted])) == posted

      File.write!(ctx.all, [whole, one])

      assert {:error, "this file holds 2 backups" <> _} =
               Backup.restore(ctx.all, target, force: true)

      assert {:ok, _} = Backup.restore(ctx.all, target, force: true, backup: 2)
      assert day(target) == "day one"
    end

    test "--backup on a file with one backup, and on none", ctx do
      [one | _] = ctx.backups
      File.write!(ctx.all, one)

      assert {:error, reason} = Backup.restore(ctx.all, ctx.dir, force: true, backup: 2)

      assert reason =~
               ~r/\Athere is no backup 2 to restore in this file\. It holds 1 whole backup: 1 from #{@at} \(UTC\)\z/

      assert {:ok, _} = Backup.restore(ctx.all, ctx.dir, force: true, backup: 1)
      assert day(ctx.dir) == "day one"

      File.write!(ctx.all, "not a backup")

      assert {:error, "it is not a techat backup" <> _} =
               Backup.restore(ctx.all, ctx.dir, force: true, backup: 1)
    end

    test "of many, the first and the last five are listed", ctx do
      [one | _] = ctx.backups
      File.write!(ctx.all, List.duplicate(one, 9))
      assert {:error, reason} = Backup.restore(ctx.all, ctx.dir, force: true)

      assert reason =~
               ~r/9 backups, one after the other: 1 from #{@at}, …, 5 from .*, 9 from #{@at} \(UTC\)/

      refute reason =~ "4 from"
    end

    test "the command's options", _ctx do
      alias Techat.Release

      assert Release.restore_options(["--backup", "2", "--force", "--keep-connections"]) ==
               {:ok, [keep_connections: true, force: true, backup: 2]}

      for text <- ["x", "0", "-1", "2x", ""] do
        assert {:usage, sentence} = Release.run(["restore", "file", "--backup", text])

        assert sentence =~
                 "--backup takes the number of a backup in the file, 1 for the first; it was"
      end

      for flags <- [
            ["--backup"],
            ["--backup", "1", "--backup", "2"],
            ["--force", "--force"],
            ["--last"]
          ],
          do: assert({:usage, "Usage: " <> _} = Release.run(["restore", "file" | flags]))

      assert {:usage, "Usage: " <> _} = Release.run(["restore", "--undo", "--backup", "2"])
    end
  end

  describe "a damaged or crafted archive is refused and the data folder does not change" do
    setup ctx do
      seed(ctx)
      archive = Path.join(ctx.root, "backup.tar.gz")
      {:ok, _} = Backup.create(ctx.dir, archive)
      unpacked = Path.join(ctx.root, "unpacked")
      File.mkdir_p!(unpacked)
      {:ok, _names, bytes} = Archive.entries(archive)
      :ok = Archive.unpack(archive, unpacked, bytes)
      %{unpacked: unpacked}
    end

    # Writes a tar.gz of `entries` ({name_in_archive, path_on_disk}).
    defp craft(ctx, entries) do
      path = Path.join(ctx.root, "crafted-#{System.unique_integer([:positive])}.tar.gz")
      {:ok, tar} = :erl_tar.open(String.to_charlist(path), [:write, :compressed])

      for {name, source} <- entries,
          do: :ok = :erl_tar.add(tar, String.to_charlist(source), String.to_charlist(name), [])

      :ok = :erl_tar.close(tar)
      path
    end

    # Every file of the real backup, from the unpacked copy.
    defp whole(ctx) do
      for path <- Path.wildcard(Path.join(ctx.unpacked, "**"), match_dot: true),
          File.regular?(path),
          do: {Path.relative_to(path, ctx.unpacked), path}
    end

    defp base(ctx) do
      [
        {"manifest.json", Path.join(ctx.unpacked, "manifest.json")},
        {"techat.db", Path.join(ctx.unpacked, "techat.db")}
      ]
    end

    # A manifest that matches the given files, as a forger would write.
    defp with_manifest(ctx, files) do
      manifest = Techat.Backup.Manifest.build(files, %{}, 0)
      path = Path.join(ctx.root, "forged-#{System.unique_integer([:positive])}.json")
      File.write!(path, Jason.encode!(manifest))
      [{"manifest.json", path} | files]
    end

    defp refused(ctx, archive, pattern) do
      before = listing(ctx.dir)
      assert {:error, reason} = Backup.restore(archive, ctx.dir, force: true)
      assert reason =~ pattern
      assert listing(ctx.dir) == before
      refute File.exists?(Path.join(ctx.root, "evil"))
    end

    test "a path outside the data folder", ctx do
      evil = Path.join(ctx.root, "x")
      File.write!(evil, "x")
      refused(ctx, craft(ctx, base(ctx) ++ [{"../evil", evil}]), "outside the data folder")
      refused(ctx, craft(ctx, base(ctx) ++ [{"uploads/../../evil", evil}]), "outside")
    end

    test "a symlink", ctx do
      # A file of the test's own, outside the data folder: adding a link to
      # an archive asks whether its target can be written, and for a system
      # file that question can hang on macOS (#202).
      target = Path.join(ctx.root, "target")
      File.write!(target, "x")
      link = Path.join(ctx.root, "link")
      File.ln_s!(target, link)
      refused(ctx, craft(ctx, base(ctx) ++ [{"secret_key_base", link}]), "a link")
    end

    test "a file it never holds", ctx do
      other = Path.join(ctx.root, "other")
      File.write!(other, "x")
      refused(ctx, craft(ctx, base(ctx) ++ [{"config.exs", other}]), "never does")
    end

    test "a file that fails its checksum", ctx do
      [name] = Path.wildcard(Path.join(ctx.unpacked, "uploads/*/*/*"))
      File.write!(name, "tampered bytes")
      refused(ctx, craft(ctx, whole(ctx)), "does not match its checksum")
    end

    test "a file missing from the manifest", ctx do
      refused(ctx, craft(ctx, base(ctx)), "do not match its manifest")
    end

    test "something that is not a backup", ctx do
      junk = Path.join(ctx.root, "junk.tar.gz")
      File.write!(junk, "not a tar file")
      refused(ctx, junk, "it is not a techat backup (not a .tar.gz file)")
    end

    # What `backup - >file 2>&1` left on Linux up to 1.5.3.
    test "a backup whose start its own message overwrote, and says so (#247)", ctx do
      said = "Backed up 6 members, 4 rooms, 312 messages and 9 uploads to standard output.\n"
      swept = "Removed 1 working folder left by an interrupted backup or restore (.backup-1).\n"
      whole = File.read!(craft(ctx, whole(ctx)))
      file = Path.join(ctx.root, "cron.tar.gz")

      for text <- [said, swept <> said] do
        lost = byte_size(text)
        File.write!(file, [text, binary_part(whole, lost, byte_size(whole) - lost)])

        refused(
          ctx,
          file,
          "the start of this backup was overwritten by the message techatctl printed, because " <>
            "both were sent to the same file (`2>&1`). It cannot be repaired. Use another backup"
        )
      end

      # A log of such messages is no backup, nor is one with a whole backup after it.
      accented = "Backed up 1 member, 1 room, 0 messages and 0 uploads to /b/é.tar.gz.\n"

      for other <- [
            String.duplicate(said, 100),
            said <> accented,
            [said, whole],
            [accented, whole]
          ] do
        File.write!(file, other)
        refused(ctx, file, "it is not a techat backup (not a .tar.gz file)")
      end
    end

    test "a damaged database, even with a manifest that matches it", ctx do
      db = Path.join(ctx.root, "damaged.db")
      good = File.read!(Path.join(ctx.unpacked, "techat.db"))
      # Keep the header, wreck the pages after it.
      File.write!(db, binary_part(good, 0, 100) <> :binary.copy(<<0xFF>>, byte_size(good) - 100))
      refused(ctx, craft(ctx, with_manifest(ctx, [{"techat.db", db}])), "damaged")

      File.write!(db, "not a database at all")
      refused(ctx, craft(ctx, with_manifest(ctx, [{"techat.db", db}])), "damaged")
    end

    test "a database that is not techat's", ctx do
      other = Path.join(ctx.root, "other.db")
      {:ok, conn} = Exqlite.Sqlite3.open(other)

      :ok =
        Exqlite.Sqlite3.execute(conn, "CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT)")

      Exqlite.Sqlite3.close(conn)
      refused(ctx, craft(ctx, with_manifest(ctx, [{"techat.db", other}])), "not one techat made")

      # A migrations table, but with a version this techat never had.
      :ok =
        then(Exqlite.Sqlite3.open(other), fn {:ok, c} ->
          :ok = Exqlite.Sqlite3.execute(c, "CREATE TABLE schema_migrations (version INTEGER)")

          :ok =
            Exqlite.Sqlite3.execute(c, "INSERT INTO schema_migrations VALUES (20200101000000)")

          Exqlite.Sqlite3.close(c)
        end)

      refused(ctx, craft(ctx, with_manifest(ctx, [{"techat.db", other}])), "not one techat made")
    end

    test "one that would unpack to more than the ceiling, though it is small", ctx do
      # 50 MB of zeros as an upload: a few kilobytes compressed.
      big = Path.join(ctx.root, "zeros")
      File.write!(big, :binary.copy(<<0>>, 50_000_000))
      archive = craft(ctx, base(ctx) ++ [{"uploads/ab/cd/" <> String.duplicate("ef", 16), big}])
      assert File.stat!(archive).size < 1_000_000

      before = listing(ctx.dir)

      assert {:error, reason} =
               Backup.restore(archive, ctx.dir, force: true, max_bytes: 10_000_000)

      assert reason =~ "would unpack to 50 MB, more than the 10 MB TECHAT_MAX_RESTORE_GB allows"
      assert listing(ctx.dir) == before
      # Nothing was unpacked: the staging folder is gone and held no 50 MB.
      assert Path.wildcard(Path.join(ctx.dir, ".restore-*"), match_dot: true) == []
    end

    test "unpacking stops once more is written than the entries declared", ctx do
      big = Path.join(ctx.root, "zeros")
      File.write!(big, :binary.copy(<<0>>, 5_000_000))
      archive = craft(ctx, base(ctx) ++ [{"uploads/ab/cd/" <> String.duplicate("ef", 16), big}])
      {:ok, _names, bytes} = Archive.entries(archive)
      assert bytes > 5_000_000

      into = Path.join(ctx.root, "into")
      File.mkdir_p!(into)
      # An archive that declares less than it holds, as `unpack` sees it.
      assert {:error, reason} = Archive.unpack(archive, into, 1_000_000)
      assert reason =~ "holds more than its entries declare"

      assert :ok =
               Archive.unpack(
                 archive,
                 Path.join(ctx.root, "into2") |> tap(&File.mkdir_p!/1),
                 bytes
               )
    end

    test "the ceiling defaults to TECHAT_MAX_RESTORE_GB, 100 GB" do
      assert Backup.max_restore_bytes() == 100_000_000_000
    end

    test "odd mode bits in the archive never reach the data folder", ctx do
      odd = Path.join(ctx.root, "setuid")
      File.cp!(Path.join(ctx.unpacked, "secret_key_base"), odd)
      File.chmod!(odd, 0o6777)

      entries =
        Enum.map(whole(ctx), fn
          {"secret_key_base", _} -> {"secret_key_base", odd}
          entry -> entry
        end)

      empty = Path.join(ctx.root, "fresh")
      assert {:ok, _} = Backup.restore(craft(ctx, entries), empty)

      for path <- Path.wildcard(Path.join(empty, "**"), match_dot: true),
          path not in [Techat.ServingLock.path(empty), Techat.RestoreLock.path(empty)] do
        if File.dir?(path),
          do: assert(mode(path) in [0o700, 0o755], path),
          else: assert(mode(path) == 0o600, path)
      end

      assert mode(Path.join(empty, "uploads")) == 0o700
    end
  end

  test "a backup taken while messages are posted restores to an intact database", ctx do
    {owner, room, _name} = seed(ctx, 1)
    archive = Path.join(ctx.root, "backup.tar.gz")
    parent = self()

    Database.with_repo(ctx.db, fn pid ->
      poster =
        Task.async(fn ->
          Repo.put_dynamic_repo(pid)
          post_until_told(owner, room, parent, 0)
        end)

      # Wait until posting is under way, then back up mid-stream.
      assert_receive {:posted, 20}, 10_000
      assert {:ok, %{manifest: manifest}} = Backup.create(ctx.dir, archive)
      send(poster.pid, :stop)
      posted = Task.await(poster, 30_000)
      assert manifest["counts"]["messages"] > 20
      assert manifest["counts"]["messages"] <= posted + 1
    end)

    restored = Path.join(ctx.root, "restored")
    assert {:ok, _} = Backup.restore(archive, restored)
    db = Path.join(restored, "techat.db")
    assert Database.intact?(db)

    assert Database.with_repo(db, fn _ -> Repo.query!("PRAGMA integrity_check").rows end) == [
             ["ok"]
           ]
  end

  defp post_until_told(owner, room, parent, n) do
    receive do
      :stop -> n
    after
      0 ->
        post(owner, room, "loop #{n}")
        if n == 20, do: send(parent, {:posted, 20})
        post_until_told(owner, room, parent, n + 1)
    end
  end

  test "a backup taken while uploads are deleted holds a row for every file it has", ctx do
    {owner, _room, _} = seed(ctx, 1)

    names =
      for n <- 1..200 do
        hex = :crypto.hash(:md5, "file #{n}") |> Base.encode16(case: :lower)
        name = "#{binary_part(hex, 0, 2)}/#{binary_part(hex, 2, 2)}/#{hex}"
        upload(ctx_dir: ctx.dir, db: ctx.db, owner: owner, name: name, bytes: "file #{n}")
        name
      end

    # Deletes as the app does: the row commits, then the file goes. The
    # backup's database copy is taken between the two for some of them.
    deleted = fn ->
      Database.with_repo(ctx.db, fn _ ->
        for name <- names do
          Repo.query!("DELETE FROM uploads WHERE stored_name = ?1", [name])
          File.rm!(Path.join([ctx.dir, "uploads", name]))
        end
      end)
    end

    archive = Path.join(ctx.root, "backup.tar.gz")
    hook = fn _ -> Task.await(Task.async(deleted), 30_000) end
    assert {:ok, %{manifest: manifest}} = Backup.create(ctx.dir, archive, after_snapshot: hook)

    # Every file was gone by the time files were copied, so every row the
    # copy holds (but the first) is listed as missing, and no file came
    # without a row.
    assert length(manifest["missing"]) == 200

    restored = Path.join(ctx.root, "restored")
    assert {:ok, _} = Backup.restore(archive, restored)

    rows =
      Database.with_repo(Path.join(restored, "techat.db"), fn _ ->
        Repo.query!("SELECT stored_name FROM uploads").rows |> List.flatten()
      end)

    files =
      Path.wildcard(Path.join(restored, "uploads/*/*/*"))
      |> Enum.map(&Path.relative_to(&1, Path.join(restored, "uploads")))

    for row <- rows, do: assert(row in files or "uploads/#{row}" in manifest["missing"])
    for file <- files, do: assert(file in rows)
  end

  test "a file whose row is gone from the database copy is not backed up", ctx do
    {_owner, _room, name} = seed(ctx, 1)
    write_upload(ctx.dir, "cd/ef/" <> String.duplicate("cd", 16), "an orphan")
    archive = Path.join(ctx.root, "backup.tar.gz")

    {:ok, entries, _bytes} =
      with({:ok, _} <- Backup.create(ctx.dir, archive), do: Archive.entries(archive))

    assert ("uploads/" <> name) in entries
    refute Enum.any?(entries, &String.starts_with?(&1, "uploads/cd/"))
  end

  test "a backup made by an older version restores into this one, migrated", ctx do
    [oldest | _] = migrations = Enum.sort(Database.migrations())
    assert length(migrations) > 2

    Database.with_repo(ctx.db, fn pid ->
      Ecto.Migrator.run(Repo, :up, to: oldest, dynamic_repo: pid, log: false)
    end)

    assert Database.schema_version(ctx.db) == oldest
    archive = Path.join(ctx.root, "old.tar.gz")

    assert {:ok, %{manifest: %{"schema_version" => ^oldest}}} =
             Backup.create(ctx.dir, archive)

    restored = Path.join(ctx.root, "restored")
    assert {:ok, %{migrations_run: ran}} = Backup.restore(archive, restored)
    assert ran == length(migrations) - 1

    assert Database.schema_version(Path.join(restored, "techat.db")) ==
             Database.latest_migration()
  end

  test "a backup from a newer techat is refused", ctx do
    seed(ctx)

    Database.with_repo(ctx.db, fn _ ->
      Repo.query!("INSERT INTO schema_migrations (version) VALUES (99991231000000)")
    end)

    archive = Path.join(ctx.root, "newer.tar.gz")
    {:ok, _} = Backup.create(ctx.dir, archive)
    target = Path.join(ctx.root, "target")
    assert {:error, reason} = Backup.restore(archive, target)
    assert reason =~ "newer version of techat"
  end

  defp outbound_paused(db) do
    Database.with_repo(db, fn _ ->
      Repo.query!("SELECT value FROM instance_settings WHERE key = 'outbound_paused'").rows
    end)
  end

  defp instance_id(db) do
    Database.with_repo(db, fn _ ->
      [[id]] = Repo.query!("SELECT value FROM instance_settings WHERE key = 'instance_id'").rows
      id
    end)
  end

  test "a restore pauses outbound webhooks and keeps the instance id", ctx do
    seed(ctx)
    id = instance_id(ctx.db)

    Database.with_repo(ctx.db, fn _ ->
      Repo.query!("INSERT INTO link_connections (status) VALUES ('active')")
    end)

    assert outbound_paused(ctx.db) == []
    archive = Path.join(ctx.root, "backup.tar.gz")
    {:ok, _} = Backup.create(ctx.dir, archive)
    # The backup itself is left as it was.
    assert outbound_paused(ctx.db) == []

    restored = Path.join(ctx.root, "restored")
    assert {:ok, %{outbound_paused: true}} = Backup.restore(archive, restored)
    assert outbound_paused(Path.join(restored, "techat.db")) == [["true"]]

    Database.with_repo(Path.join(restored, "techat.db"), fn _ ->
      assert [["paused", "restore", 1]] =
               Repo.query!("SELECT status,reason,paused_at IS NOT NULL FROM link_connections").rows
    end)

    assert instance_id(Path.join(restored, "techat.db")) == id

    kept = Path.join(ctx.root, "kept")

    assert {:ok, %{outbound_paused: false}} =
             Backup.restore(archive, kept, keep_connections: true)

    assert outbound_paused(Path.join(kept, "techat.db")) == []

    Database.with_repo(Path.join(kept, "techat.db"), fn _ ->
      assert [["active"]] = Repo.query!("SELECT status FROM link_connections").rows
    end)
  end

  # #140: the database moves into place right after `pause_restored`, its
  # last repo step. The move must find that repo's connections closed: no
  # write-ahead file left beside it in the staging folder, and the pause
  # already in the file that moved.
  test "a restore moves its database only once its last connection has closed", ctx do
    seed(ctx, 1)
    archive = Path.join(ctx.root, "backup.tar.gz")
    {:ok, _} = Backup.create(ctx.dir, archive)
    db = Path.join(ctx.dir, "techat.db")

    for round <- 1..20 do
      hook = fn to ->
        if to == db do
          left = Path.wildcard(Path.join(ctx.dir, ".restore-*/new/techat.db-*"))
          send(self(), {:moved, left, outbound_paused_in_file(db)})
        end

        :ok
      end

      assert {:ok, %{outbound_paused: true}} =
               Backup.restore(archive, ctx.dir, force: true, after_rename: hook)

      assert_received {:moved, left, paused}
      assert left == [], "round #{round}: #{inspect(left)} beside the database as it moved"
      assert paused, "round #{round}: the pause was not in the database that moved"
      assert Path.wildcard(Path.join(ctx.dir, "techat.db-*")) == []
    end
  end

  test "with_repo returns once its connections have closed and the file is whole", ctx do
    {:ok, _, _} = Database.migrate(ctx.db)

    for round <- 1..20 do
      Database.with_repo(ctx.db, fn _ ->
        Repo.query!(
          "INSERT INTO instance_settings (key, value, updated_at) " <>
            "VALUES ('outbound_paused', ?1, ?2) " <>
            "ON CONFLICT (key) DO UPDATE SET value = excluded.value",
          [to_string(rem(round, 2) == 1), now()]
        )
      end)

      assert Path.wildcard(ctx.db <> "-*") == [], "round #{round}"
      assert outbound_paused_in_file(ctx.db) == (rem(round, 2) == 1), "round #{round}"
    end
  end

  # Read straight from the file, read-only and ignoring any write-ahead file
  # (`immutable=1`), so what it holds is what moved.
  defp outbound_paused_in_file(path) do
    {:ok, db} = Exqlite.Sqlite3.open("file:#{path}?immutable=1", mode: :readonly)

    try do
      {:ok, stmt} =
        Exqlite.Sqlite3.prepare(
          db,
          "SELECT value FROM instance_settings WHERE key = 'outbound_paused'"
        )

      {:ok, rows} = Exqlite.Sqlite3.fetch_all(db, stmt)
      Exqlite.Sqlite3.release(db, stmt)
      rows == [["true"]]
    after
      Exqlite.Sqlite3.close(db)
    end
  end

  test "an empty search index is rebuilt after a restore", ctx do
    seed(ctx)
    Database.with_repo(ctx.db, fn _ -> Repo.query!("DELETE FROM messages_fts") end)
    archive = Path.join(ctx.root, "backup.tar.gz")
    {:ok, _} = Backup.create(ctx.dir, archive)

    restored = Path.join(ctx.root, "restored")
    assert {:ok, %{messages_indexed: 3}} = Backup.restore(archive, restored)
  end
end
