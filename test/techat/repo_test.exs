defmodule Techat.RepoTest do
  # Changes TECHAT_DATA for a moment, so never async.
  use ExUnit.Case, async: false

  setup do
    dir = Path.join(System.tmp_dir!(), "techat-repo-test-#{System.unique_integer([:positive])}")
    previous = System.get_env("TECHAT_DATA")
    System.put_env("TECHAT_DATA", dir)

    on_exit(fn ->
      if previous,
        do: System.put_env("TECHAT_DATA", previous),
        else: System.delete_env("TECHAT_DATA")

      File.rm_rf!(dir)
    end)

    %{path: Path.join(dir, "techat.db")}
  end

  defp journal_mode(path) do
    {:ok, db} = Exqlite.Sqlite3.open(path)
    {:ok, stmt} = Exqlite.Sqlite3.prepare(db, "PRAGMA journal_mode")
    {:row, [mode]} = Exqlite.Sqlite3.step(db, stmt)
    Exqlite.Sqlite3.close(db)
    mode
  end

  test "starting on the empty file `mix ecto.create` leaves switches it to WAL first", %{
    path: path
  } do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, "")

    assert {:ok, config} = Techat.Repo.init(:supervisor, [])
    assert config[:database] == path
    assert journal_mode(path) == "wal"
  end

  test "starting on a database in rollback-journal mode, as a backup's copy is, switches it first",
       %{path: path} do
    File.mkdir_p!(Path.dirname(path))
    {:ok, db} = Exqlite.Sqlite3.open(path)
    :ok = Exqlite.Sqlite3.execute(db, "PRAGMA journal_mode = DELETE; CREATE TABLE t (x)")
    Exqlite.Sqlite3.close(db)
    assert journal_mode(path) == "delete"

    assert {:ok, _} = Techat.Repo.init(:supervisor, [])
    assert journal_mode(path) == "wal"
  end

  test "a restore logs nothing: no pool connection loses the race to switch to WAL",
       %{path: path} do
    # A backup's database is in rollback-journal mode; restore opens it with
    # a pool of two. Before the switch moved into Repo.init, one restore in
    # a dozen or so logged "database is locked" and then succeeded.
    dir = Path.dirname(path)
    File.mkdir_p!(dir)
    {:ok, _, _} = Techat.Backup.Database.migrate(path)
    archive = Path.join(dir, "b.tar.gz")
    {:ok, _} = Techat.Backup.create(dir, archive)

    log =
      ExUnit.CaptureLog.capture_log([level: :debug], fn ->
        for i <- 1..40 do
          into = Path.join(dir, "restore-#{i}")
          assert {:ok, _} = Techat.Backup.restore(archive, into)
        end
      end)

    refute log =~ "locked"
    refute log =~ "[error]"
  end

  test "a data folder techat cannot write stops the start with a sentence naming TECHAT_DATA",
       %{path: path} do
    dir = Path.dirname(path)
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o500)
    on_exit(fn -> File.chmod(dir, 0o700) end)

    error = assert_raise RuntimeError, fn -> Techat.Repo.init(:supervisor, []) end
    assert error.message =~ "techat cannot write to #{dir} (permission denied)"
    assert error.message =~ "TECHAT_DATA must name a folder"
  end

  test "a database file techat cannot write stops the start with a sentence", %{path: path} do
    File.mkdir_p!(Path.dirname(path))
    {:ok, db} = Exqlite.Sqlite3.open(path)
    :ok = Exqlite.Sqlite3.execute(db, "PRAGMA journal_mode = DELETE; CREATE TABLE t (x)")
    Exqlite.Sqlite3.close(db)
    File.chmod!(path, 0o400)

    error = assert_raise RuntimeError, fn -> Techat.Repo.init(:supervisor, []) end
    assert error.message =~ "techat cannot open its database #{path} for writing"
  end

  test "only starting the repo touches the file, not reading its config", %{path: path} do
    assert {:ok, _} = Techat.Repo.init(:runtime, [])
    refute File.exists?(path)
  end
end
