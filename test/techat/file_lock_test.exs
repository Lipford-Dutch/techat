defmodule Techat.FileLockTest do
  @moduledoc """
  The lock on the data folder and on a backup's working folder: one owner at
  a time, across operating system processes, and asking whether it is held
  never keeps anyone from taking it.

  Not `async`: most tests start a VM or two, which other tests running at the
  same time can slow down until `:peer` gives up on it.
  """
  use ExUnit.Case, async: false

  import TechatWeb.ConnCase, only: [eventually: 3]

  alias Exqlite.Sqlite3
  alias Techat.{Backup, FileLock, RestoreLock, ServingLock}

  setup do
    path = Path.join(System.tmp_dir!(), "techat-lock-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm(path) end)
    %{path: path}
  end

  # Another operating system process: SQLite answers differently inside one.
  defp start_vm do
    paths = Enum.flat_map(:code.get_path(), &[~c"-pa", &1])
    {:ok, vm, _} = :peer.start_link(%{connection: :standard_io, args: paths})
    vm
  catch
    :exit, :timeout ->
      flunk("the test's second Erlang VM did not start in time; this says nothing about the lock")
  end

  # Takes the lock in that VM, held there by a process that stays.
  defp take_in(vm, path), do: :peer.call(vm, Agent, :start, [FileLock, :take, [path]], 30_000)

  # Asks without a pause, from four processes here and four in `vm`, until
  # the test ends.
  defp ask_all_the_time(vm, path) do
    code = "ask = fn ask -> Techat.FileLock.held?(path); ask.(ask) end; ask.(ask)"

    for _ <- 1..4 do
      start_supervised!({Task, fn -> Code.eval_string(code, path: path) end}, id: make_ref())
      :ok = :peer.cast(vm, Code, :eval_string, [code, [path: path]])
    end
  end

  # A real `SELECT` in another process, stopped just as SQLite gets in to
  # read (see the script). The function returned lets it go on and waits
  # until it has read; it keeps the file open until the test ends.
  defp stop_a_reader_getting_in(path) do
    script = Path.expand("../support/stopped_reader.py", __DIR__)

    port =
      Port.open({:spawn_executable, System.find_executable("python3")}, [
        :binary,
        line: 100,
        args: [script, path]
      ])

    assert_receive {^port, {:data, {:eol, "in"}}}, 10_000

    fn ->
      Port.command(port, "\n")
      assert_receive {^port, {:data, {:eol, "read " <> result}}}, 10_000
      result
    end
  end

  test "it has one owner, in this process and in another", %{path: path} do
    refute FileLock.held?(path)
    {:ok, lock} = FileLock.take(path)
    vm = start_vm()

    assert FileLock.held?(path)
    assert :peer.call(vm, FileLock, :held?, [path])
    assert FileLock.take(path) == :busy
    assert :peer.call(vm, FileLock, :take, [path]) == :busy

    FileLock.release(lock)
    refute FileLock.held?(path)
    refute :peer.call(vm, FileLock, :held?, [path])

    # And the other way round, until that VM is gone.
    {:ok, _} = take_in(vm, path)
    assert FileLock.held?(path)
    assert FileLock.take(path) == :busy
    :peer.stop(vm)
    assert eventually(fn -> not FileLock.held?(path) end, 10_000, 20)
    assert {:ok, _} = FileLock.take(path)
  end

  test "asking all the time never keeps anyone from taking it, or hides an owner", %{path: path} do
    # Both first: a VM should not have to start while the others ask.
    asking = start_vm()
    vm = start_vm()
    ask_all_the_time(asking, path)

    for _ <- 1..300 do
      assert {:ok, lock} = FileLock.take(path)
      assert FileLock.held?(path)
      assert :peer.call(vm, FileLock, :held?, [path])
      assert FileLock.take(path) == :busy
      FileLock.release(lock)
    end
  end

  test "nor does someone who never finishes asking", %{path: path} do
    {:ok, reader} = Sqlite3.open(path)
    :ok = Sqlite3.execute(reader, "BEGIN")
    :ok = Sqlite3.execute(reader, "SELECT count(*) FROM sqlite_master")

    assert {:ok, lock} = FileLock.take(path)
    assert FileLock.held?(path)
    assert FileLock.take(path) == :busy

    Sqlite3.close(reader)
    assert FileLock.held?(path)
    FileLock.release(lock)
    refute FileLock.held?(path)
  end

  test "a reader stopped as it gets in: refused, not held unseen", %{path: path} do
    vm = start_vm()
    let_go = stop_a_reader_getting_in(path)

    assert FileLock.take(path) == :unseen
    # Nothing is left half held: another process may be next.
    assert :peer.call(vm, FileLock, :take, [path], 30_000) == :unseen
    refute FileLock.held?(path)
    refute :peer.call(vm, FileLock, :held?, [path])

    # Nobody held it, so the reader gets its answer.
    assert let_go.() == "0"
    assert {:ok, lock} = FileLock.take(path)
    assert FileLock.held?(path)
    assert :peer.call(vm, FileLock, :held?, [path])
    assert :peer.call(vm, FileLock, :take, [path]) == :busy
    FileLock.release(lock)
  end

  test "a reader that gets in while it is being taken: held, and seen by all", %{path: path} do
    vm = start_vm()
    let_go = stop_a_reader_getting_in(path)
    taking = Task.async(fn -> FileLock.take(path) end)
    # It cannot be done yet, and has not given up.
    assert Task.yield(taking, 300) == nil
    let_go.()

    assert {:ok, lock} = Task.await(taking, 30_000)
    assert FileLock.held?(path)
    assert :peer.call(vm, FileLock, :held?, [path])
    FileLock.release(lock)
  end

  test "a server does not start on a folder it cannot be seen to hold" do
    dir = Path.join(System.tmp_dir!(), "techat-unseen-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    stop_a_reader_getting_in(ServingLock.path(dir))
    test = self()
    on_lock = fn -> send(test, :cleared) end

    assert {:error, {reason, _}} =
             start_supervised({ServingLock, dir: dir, on_lock: on_lock})

    assert reason =~ "techat did not start. End that program, then start techat again."
    # It has touched nothing, and a restore is right that no server runs.
    refute_received :cleared
    refute ServingLock.held?(dir)
  end

  describe "a file that cannot be locked, though nobody holds it" do
    # SQLite refuses it with an error other than "it is locked", as it does
    # on a full disk, which a test cannot have everywhere.
    defp unusable(path), do: File.write!(path, String.duplicate("not a database ", 100))

    setup do
      dir = Path.join(System.tmp_dir!(), "techat-unusable-#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)
      %{dir: dir}
    end

    test "is not said to be held by someone", %{path: path} do
      unusable(path)
      reason = "the lock file #{path} could not be used (file is not a database)"

      assert FileLock.take(path) == {:error, reason}
      assert FileLock.take_alone(path) == {:error, reason}
      assert FileLock.share(path) == {:error, reason}
      assert FileLock.state(path) == {:error, reason}
      # Nothing is removed as abandoned on such an answer.
      assert FileLock.held?(path)
    end

    # SQLite says yes to every request on a file it can only read, and locks
    # nothing.
    test "nor is one this user cannot write taken for a lock", %{dir: dir} do
      path = RestoreLock.path(dir)
      File.write!(path, "")
      File.chmod!(path, 0o444)
      assert {:error, reason} = FileLock.take(path)
      assert reason =~ "the lock file #{path} is not writable for this user"
      assert FileLock.take_alone(path) == {:error, reason}

      # Nor is another owner's lock on it taken for one's own.
      File.chmod!(path, 0o644)
      {:ok, theirs} = FileLock.take_alone(path)
      File.chmod!(path, 0o444)
      assert FileLock.take(path) == {:error, reason}
      assert FileLock.take_alone(path) == {:error, reason}
      FileLock.release(theirs)

      # To share it, reading is enough, and that does keep a restore out.
      {:ok, shared} = RestoreLock.share(dir)
      File.chmod!(path, 0o644)
      assert {:error, "a techatctl command is using" <> _} = RestoreLock.take(dir)
      FileLock.release(shared)
    end

    test "a restore and a server do not go ahead on one they cannot write", %{dir: dir} do
      for lock <- [RestoreLock.path(dir), ServingLock.path(dir)] do
        File.write!(lock, "")
        File.chmod!(lock, 0o444)
        assert {:error, reason} = Backup.restore("no-such-file", dir)
        assert reason =~ "the lock file #{lock} is not writable for this user"
        assert reason =~ "Put that right" or reason =~ "put that right"
        File.chmod!(lock, 0o644)
      end

      File.chmod!(ServingLock.path(dir), 0o444)
      assert {:error, {reason, _}} = start_supervised({ServingLock, dir: dir})
      assert reason =~ "the lock file #{ServingLock.path(dir)} is not writable for this user"
    end

    test "one this user cannot read is a sentence too, for all of them", %{dir: dir} do
      path = RestoreLock.path(dir)
      File.write!(path, "")
      File.chmod!(path, 0o000)

      for answer <- [
            Backup.unfinished_restore(dir),
            Backup.restore("no-such-file", dir),
            Backup.create(dir, Path.join(dir, "backup.tar.gz")),
            RestoreLock.share(dir)
          ] do
        assert {:error, sentence} = answer
        assert sentence =~ "the lock file #{path} could not be opened"
        refute sentence =~ "\n"
      end
    end

    test "nor is one that cannot be opened", %{dir: dir} do
      # A folder where the file should be.
      reason =
        "the lock file #{dir} could not be opened (it must belong to the user techat runs as; " <>
          "chown gives it to them)"

      assert FileLock.take(dir) == {:error, reason}
      assert FileLock.take_alone(dir) == {:error, reason}
      assert FileLock.share(dir) == {:error, reason}
      assert FileLock.state(dir) == {:error, reason}
    end

    test "is said to be on a full disk only when the disk is full", %{path: path} do
      full = "the disk that holds #{path} is full"

      assert FileLock.sentence(path, "database or disk is full", fn _ -> flunk("asked") end) ==
               full

      for reason <- [:database_open_failed, "unable to open database file", "disk I/O error"] do
        dir = Path.dirname(path)
        assert FileLock.sentence(path, reason, fn ^dir -> true end) == full
        assert FileLock.sentence(path, reason, fn ^dir -> false end) =~ "the lock file #{path}"
        # This disk is not.
        assert FileLock.sentence(path, reason) =~ "the lock file #{path}"
      end

      assert FileLock.sentence(path, "file is not a database", fn _ -> true end) =~
               "not a database"
    end

    # Real volumes, which macOS lets anyone make. On Linux
    # `scripts/docker-check.sh` fills a disk of its own.
    if :os.type() == {:unix, :darwin} do
      for fs <- ["APFS", "HFS+"] do
        test "is on a full #{fs} volume, and says so", %{dir: dir} do
          image = Path.join(dir, "small.dmg")
          volume = Path.join(dir, "volume")
          File.mkdir_p!(volume)
          create = ["create", "-size", "20m", "-fs", unquote(fs), "-volname", "small", image]
          {_, 0} = System.cmd("hdiutil", create, stderr_to_stdout: true)
          attach = ["attach", "-nobrowse", "-mountpoint", volume, image]
          {_, 0} = System.cmd("hdiutil", attach, stderr_to_stdout: true)
          detach = ["detach", "-force", volume]
          on_exit(fn -> System.cmd("hdiutil", detach, stderr_to_stdout: true) end)

          for size <- [1_048_576, 65_536, 4_096, 1], do: fill(volume, size, 0)
          path = RestoreLock.path(volume)

          for answer <- [
                FileLock.take_alone(path),
                FileLock.take(ServingLock.path(volume)),
                Backup.restore("no-such-file", volume)
              ] do
            assert {:error, reason} = answer
            assert reason =~ "the disk that holds #{volume}"
            assert reason =~ "is full"
          end
        end
      end

      defp fill(volume, size, n) do
        data = :binary.copy("x", size)

        case File.write(Path.join(volume, "fill-#{size}-#{n}"), data, [:sync]) do
          :ok when n < 5_000 -> fill(volume, size, n + 1)
          _ -> :ok
        end
      end
    end

    test "a server says so, and touches nothing", %{dir: dir} do
      unusable(ServingLock.path(dir))
      test = self()

      assert {:error, {reason, _}} =
               start_supervised({ServingLock, dir: dir, on_lock: fn -> send(test, :cleared) end})

      assert reason ==
               "the lock file #{ServingLock.path(dir)} could not be used (file is not a database), " <>
                 "so techat did not start. Put that right, then start techat again."

      refute_received :cleared
    end

    test "a restore says so, whichever lock it is", %{dir: dir} do
      unusable(ServingLock.path(dir))
      assert {:error, serving} = Backup.restore("no-such-file", dir)
      assert serving =~ "serving.lock could not be used (file is not a database). Nothing was"

      unusable(RestoreLock.path(dir))
      assert {:error, restoring} = Backup.restore("no-such-file", dir)
      assert restoring =~ "restore.lock could not be used (file is not a database), so nothing"
    end

    test "a backup, a command and a start say so of the restore's lock", %{dir: dir} do
      unusable(RestoreLock.path(dir))

      for answer <- [
            Backup.create(dir, Path.join(dir, "backup.tar.gz")),
            RestoreLock.share(dir),
            Backup.unfinished_restore(dir)
          ] do
        assert {:error, sentence} = answer
        assert sentence =~ "restore.lock could not be used (file is not a database)"
        refute sentence =~ "restore is running on"
      end
    end
  end
end
