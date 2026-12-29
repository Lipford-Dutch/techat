defmodule Techat.FileLockTest do
  @moduledoc """
  The lock on the data folder and on a backup's working folder: one owner at
  a time, across operating system processes, and asking whether it is held
  never keeps anyone from taking it.
  """
  use ExUnit.Case, async: true

  import TechatWeb.ConnCase, only: [eventually: 3]

  alias Exqlite.Sqlite3
  alias Techat.FileLock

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

    for _ <- 1..300 do
      assert {:ok, lock} = FileLock.take(path)
      assert FileLock.held?(path)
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
end
