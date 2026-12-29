defmodule Techat.FileLockTest do
  use ExUnit.Case, async: true

  alias Techat.FileLock

  test "asking whether a lock is held never makes taking it fail" do
    path = Path.join(System.tmp_dir!(), "techat-lock-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm(path) end)
    {:ok, lock} = FileLock.take(path)
    assert FileLock.held?(path)
    FileLock.release(lock)

    ask = fn ask -> (FileLock.held?(path) && ask.(ask)) || ask.(ask) end
    for _ <- 1..4, do: start_supervised!({Task, fn -> ask.(ask) end}, id: make_ref())

    for _ <- 1..300 do
      assert {:ok, lock} = FileLock.take(path)
      FileLock.release(lock)
    end
  end
end
