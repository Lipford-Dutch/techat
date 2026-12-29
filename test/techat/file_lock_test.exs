defmodule Techat.FileLockTest do
  @moduledoc """
  The lock on the data folder and on a backup's working folder: one owner at
  a time, across operating system processes, and asking whether it is held
  never keeps anyone from taking it.
  """
  use ExUnit.Case, async: true

  import TechatWeb.ConnCase, only: [eventually: 3]

  alias Exqlite.Sqlite3
  alias Techat.{FileLock, ServingLock}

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
  end

  # Takes the lock in that VM, held there by a process that stays.
  defp take_in(vm, path), do: :peer.call(vm, Agent, :start, [FileLock, :take, [path]], 30_000)

  # Asks without a pause, from four processes here and four in another VM,
  # until the test ends.
  defp ask_all_the_time(path) do
    code = "ask = fn ask -> Techat.FileLock.held?(path); ask.(ask) end; ask.(ask)"
    vm = start_vm()

    for _ <- 1..4 do
      start_supervised!({Task, fn -> Code.eval_string(code, path: path) end}, id: make_ref())
      :ok = :peer.cast(vm, Code, :eval_string, [code, [path: path]])
    end
  end

  # Another process stopped as it gets in to read: it has the lock SQLite
  # takes there for an instant, a shared one on this byte (`unixLock`), and
  # does not go on until the function returned is called.
  defp stop_a_reader_getting_in(path) do
    File.touch!(path)

    code = """
    import fcntl, sys
    f = open(sys.argv[1], "rb")
    fcntl.lockf(f, fcntl.LOCK_SH, 1, 0x40000000)
    print("in", flush=True)
    sys.stdin.read()
    """

    port =
      Port.open({:spawn_executable, System.find_executable("python3")}, [
        :binary,
        args: ["-c", code, path]
      ])

    assert_receive {^port, {:data, "in\n"}}, 10_000
    # Its input ends, and so does it, and its lock with it.
    fn -> Port.close(port) end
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
    ask_all_the_time(path)
    vm = start_vm()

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

    let_go.()
    assert {:ok, lock} = eventually_taken(path)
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

  defp eventually_taken(path) do
    # The other process has a moment to end.
    with :unseen <- FileLock.take(path), do: FileLock.take(path)
  end
end
