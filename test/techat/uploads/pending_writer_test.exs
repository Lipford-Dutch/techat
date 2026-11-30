defmodule Techat.Uploads.PendingWriterTest do
  use ExUnit.Case, async: false

  alias Techat.Uploads.{PendingWriter, Storage}

  test "writes into the data folder, refuses more than declared, and cleans up" do
    parent = self()

    owner =
      spawn(fn ->
        {:ok, state} = PendingWriter.init(max_bytes: 5)
        send(parent, {:path, state.path})
        {:ok, state} = PendingWriter.write_chunk("abc", state)
        assert {:error, :larger_than_declared, state} = PendingWriter.write_chunk("def", state)
        {:ok, _} = PendingWriter.close(state, {:error, :larger_than_declared})
        send(parent, :closed)
        receive do: (:stop -> :ok)
      end)

    assert_receive {:path, path}
    assert Path.dirname(path) == Storage.pending_dir()
    assert String.starts_with?(path, Techat.Data.dir!())
    assert_receive :closed
    refute File.exists?(path)
    send(owner, :stop)
  end

  test "a finished file stays until its upload process ends" do
    parent = self()

    owner =
      spawn(fn ->
        {:ok, state} = PendingWriter.init(max_bytes: 3)
        {:ok, state} = PendingWriter.write_chunk("abc", state)
        {:ok, state} = PendingWriter.close(state, :done)
        send(parent, {:state, state})
        receive do: (:stop -> :ok)
      end)

    assert_receive {:state, %{path: path, watcher: watcher}}
    assert File.read!(path) == "abc"

    # The watcher removes the file once the owner ends, then ends itself.
    ref = Process.monitor(watcher)
    send(owner, :stop)
    assert_receive {:DOWN, ^ref, _, _, _}, 5_000
    refute File.exists?(path)
  end
end
