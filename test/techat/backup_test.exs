defmodule Techat.BackupTest do
  # Each test works on its own data folder with its own database file (a
  # second repo, `Techat.Backup.Database.with_repo/2`), never the sandbox,
  # since a backup reads the file as another connection would.
  use ExUnit.Case

  alias Techat.Backup
  alias Techat.Backup.{Archive, Database}
  alias Techat.Repo

  setup do
    root =
      Path.join(System.tmp_dir!(), "techat-backup-test-#{System.unique_integer([:positive])}")

    dir = Path.join(root, "data")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(root) end)
    Techat.Chat.PostLimiter.reset()
    %{root: root, dir: dir, db: Path.join(dir, "techat.db")}
  end

  # A migrated data folder with an owner, a room, `count` messages and one
  # uploaded file, written as plain rows (the context's preloads run in
  # other processes, which would not see this second repo). Returns the
  # owner's id, the room's id and the file's stored name.
  defp seed(%{dir: dir, db: db}, count \\ 3) do
    {:ok, _, _} = Database.migrate(db)

    {owner, room} =
      Database.with_repo(db, fn _ ->
        now = DateTime.utc_now() |> DateTime.to_iso8601()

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
    File.mkdir_p!(Path.join([dir, "uploads", "ab", "cd"]))
    File.write!(Path.join([dir, "uploads", name]), "the uploaded bytes")
    File.write!(Path.join(dir, "secret_key_base"), "a secret")
    File.write!(Path.join(dir, "push_keys.json"), ~s({"public_key": "p", "private_key": "k"}))
    File.mkdir_p!(Path.join(dir, "tmp"))
    File.write!(Path.join([dir, "tmp", "half-uploaded"]), "never backed up")
    {owner, room, name}
  end

  defp post(owner, room, body) do
    now = DateTime.utc_now() |> DateTime.to_iso8601()

    Repo.query!(
      "INSERT INTO messages (room_id, author_id, body, body_html, inserted_at, updated_at) " <>
        "VALUES (?1, ?2, ?3, ?3, ?4, ?4)",
      [room, owner, body, now]
    )
  end

  defp bodies(db) do
    Database.with_repo(db, fn _ ->
      Repo.query!("SELECT body FROM messages ORDER BY id").rows |> List.flatten()
    end)
  end

  test "backs up, changes data, restores and finds the earlier data, uploads included", ctx do
    {owner, room, name} = seed(ctx)
    archive = Path.join(ctx.root, "backup.tar.gz")

    assert {:ok, manifest} = Backup.create(ctx.dir, archive)
    assert %{"members" => 1, "messages" => 3, "rooms" => 2} = manifest["counts"]
    assert manifest["schema_version"] == Database.latest_migration()
    assert Bitwise.band(File.stat!(archive).mode, 0o777) == 0o600
    {:ok, entries} = Archive.entries(archive)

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

    for name <- ~w(secret_key_base push_keys.json),
        do: assert(Bitwise.band(File.stat!(Path.join(ctx.dir, name)).mode, 0o777) == 0o600)

    # What it replaced is kept, not deleted.
    assert summary.kept =~ "before-restore-"
    assert File.read!(Path.join([summary.kept, "uploads", name])) == "changed bytes"
    assert "after" in bodies(Path.join(summary.kept, "techat.db"))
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
    File.write!(archive, "")
    assert {:error, reason} = Backup.create(ctx.dir, archive)
    assert reason =~ "already exists"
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

  describe "a damaged or crafted archive is refused and nothing changes" do
    setup ctx do
      seed(ctx)
      archive = Path.join(ctx.root, "backup.tar.gz")
      {:ok, _} = Backup.create(ctx.dir, archive)
      unpacked = Path.join(ctx.root, "unpacked")
      File.mkdir_p!(unpacked)
      :ok = Archive.unpack(archive, unpacked)
      target = Path.join(ctx.root, "target")
      File.mkdir_p!(target)
      %{unpacked: unpacked, target: target}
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

    defp base(ctx) do
      [
        {"manifest.json", Path.join(ctx.unpacked, "manifest.json")},
        {"techat.db", Path.join(ctx.unpacked, "techat.db")}
      ]
    end

    defp refused(ctx, archive, pattern) do
      assert {:error, reason} = Backup.restore(archive, ctx.target, force: true)
      assert reason =~ pattern
      assert File.ls!(ctx.target) == []
      assert File.ls!(Path.dirname(ctx.target)) |> Enum.any?(&(&1 == "evil")) == false
    end

    test "a path outside the data folder", ctx do
      evil = Path.join(ctx.root, "x")
      File.write!(evil, "x")
      refused(ctx, craft(ctx, base(ctx) ++ [{"../evil", evil}]), "outside the data folder")
      refused(ctx, craft(ctx, base(ctx) ++ [{"uploads/../../evil", evil}]), "outside")
    end

    test "a symlink", ctx do
      link = Path.join(ctx.root, "link")
      File.ln_s!("/etc/passwd", link)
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
      relative = Path.relative_to(name, ctx.unpacked)
      secret = Path.join(ctx.unpacked, "secret_key_base")
      keys = Path.join(ctx.unpacked, "push_keys.json")

      archive =
        craft(
          ctx,
          base(ctx) ++ [{relative, name}, {"secret_key_base", secret}, {"push_keys.json", keys}]
        )

      refused(ctx, archive, "does not match its checksum")
    end

    test "a file missing from the manifest", ctx do
      [name] = Path.wildcard(Path.join(ctx.unpacked, "uploads/*/*/*"))
      refused(ctx, craft(ctx, base(ctx)), "do not match its manifest")
      assert File.exists?(name)
    end

    test "something that is not a backup", ctx do
      junk = Path.join(ctx.root, "junk.tar.gz")
      File.write!(junk, "not a tar file")
      refused(ctx, junk, "not a techat backup")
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
      assert {:ok, manifest} = Backup.create(ctx.dir, archive)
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

  test "a backup made by an older version restores into this one, migrated", ctx do
    [oldest | _] = migrations = migration_versions()
    assert length(migrations) > 2

    Database.with_repo(ctx.db, fn pid ->
      Ecto.Migrator.run(Repo, :up, to: oldest, dynamic_repo: pid, log: false)
    end)

    assert Database.schema_version(ctx.db) == oldest
    archive = Path.join(ctx.root, "old.tar.gz")
    assert {:ok, %{"schema_version" => ^oldest}} = Backup.create(ctx.dir, archive)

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

  test "an empty search index is rebuilt after a restore", ctx do
    seed(ctx)
    Database.with_repo(ctx.db, fn _ -> Repo.query!("DELETE FROM messages_fts") end)
    archive = Path.join(ctx.root, "backup.tar.gz")
    {:ok, _} = Backup.create(ctx.dir, archive)

    restored = Path.join(ctx.root, "restored")
    assert {:ok, %{messages_indexed: 3}} = Backup.restore(archive, restored)
  end

  defp migration_versions do
    Application.app_dir(:techat, "priv/repo/migrations")
    |> Path.join("*.exs")
    |> Path.wildcard()
    |> Enum.map(fn file -> file |> Path.basename() |> Integer.parse() |> elem(0) end)
    |> Enum.sort()
  end
end
