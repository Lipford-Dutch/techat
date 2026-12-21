defmodule Techat.StdinWatchTest do
  # The desktop app's server stops when the app that started it is gone: the
  # app holds the server's standard input open, and Techat.StdinWatch stops
  # the node when it reads end of file.
  use ExUnit.Case

  setup do
    saved = Application.get_env(:techat, :stop_on_stdin_close)

    on_exit(fn ->
      if saved == nil,
        do: Application.delete_env(:techat, :stop_on_stdin_close),
        else: Application.put_env(:techat, :stop_on_stdin_close, saved)
    end)
  end

  test "nothing watches standard input unless the setting is on" do
    Application.delete_env(:techat, :stop_on_stdin_close)
    assert Techat.StdinWatch.children() == []

    Application.put_env(:techat, :stop_on_stdin_close, false)
    assert Techat.StdinWatch.children() == []

    Application.put_env(:techat, :stop_on_stdin_close, true)
    assert Techat.StdinWatch.children() == [Techat.StdinWatch]
  end

  test "this test node runs no watcher" do
    refute Enum.any?(Supervisor.which_children(Techat.Supervisor), fn {id, _, _, _} ->
             id == Techat.StdinWatch
           end)
  end

  test "it stops at end of file, and not before" do
    {:ok, device} = StringIO.open("anything written is ignored\nand this\n")
    test = self()

    {:ok, pid} =
      Techat.StdinWatch.start_link(device: device, stop: fn -> send(test, :stopped) end)

    ref = Process.monitor(pid)
    assert_receive :stopped
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}
  end

  test "it waits while standard input stays open" do
    # A device that never answers stands for a pipe nobody writes to.
    device = spawn(fn -> Process.sleep(:infinity) end)
    test = self()

    {:ok, pid} =
      Techat.StdinWatch.start_link(device: device, stop: fn -> send(test, :stopped) end)

    refute_receive :stopped, 200
    assert Process.alive?(pid)
    Process.unlink(pid)
    Process.exit(pid, :kill)
    Process.exit(device, :kill)
  end

  # The real thing: another node, started like the release with -noshell and
  # its standard input a pipe, runs the watcher. Closing the pipe stops it,
  # through System.stop(0), with exit status 0.
  test "a node whose standard input closes stops cleanly" do
    elixir = System.find_executable("elixir") || flunk("elixir is not on the PATH")
    ebin = Path.dirname(:code.which(Techat.StdinWatch))

    script = """
    {:ok, _} = Application.ensure_all_started(:logger)
    {:ok, _} = Techat.StdinWatch.start_link()
    IO.puts(:stderr, "watching")
    Process.sleep(:infinity)
    """

    port =
      Port.open({:spawn_executable, elixir}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: ["-pa", ebin, "-e", script]
      ])

    assert_output(port, "watching", 30_000)
    {:os_pid, os_pid} = Port.info(port, :os_pid)
    # Closing the port closes the child's standard input. Port.close/1 also
    # stops listening, so watch the process itself.
    Port.close(port)
    assert gone?(os_pid, 15_000), "the node with closed standard input is still running"
  end

  defp assert_output(port, text, timeout) do
    receive do
      {^port, {:data, data}} ->
        unless data =~ text, do: assert_output(port, text, timeout)

      {^port, {:exit_status, status}} ->
        flunk("the node exited with #{status} before it was watching")
    after
      timeout -> flunk("the node did not start the watcher")
    end
  end

  defp gone?(os_pid, timeout) do
    deadline = System.monotonic_time(:millisecond) + timeout

    Stream.repeatedly(fn -> alive?(os_pid) end)
    |> Enum.reduce_while(nil, fn alive, _ ->
      cond do
        not alive -> {:halt, true}
        System.monotonic_time(:millisecond) > deadline -> {:halt, false}
        true -> Process.sleep(100) && {:cont, nil}
      end
    end)
  end

  defp alive?(os_pid) do
    {_, status} = System.cmd("kill", ["-0", to_string(os_pid)], stderr_to_stdout: true)
    status == 0
  end
end
