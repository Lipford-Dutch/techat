defmodule Techat.RestoreKilledTest do
  @moduledoc """
  A restore, and the undoing of one, ended by a real signal at every move:
  the data folder is then all old or all new, and says so itself whenever it
  is neither.

  Not `async`: it starts one Erlang VM after another.
  """
  use ExUnit.Case, async: false

  import TechatWeb.ConnCase, only: [eventually: 3]

  alias Techat.Backup
  alias Techat.Backup.Database

  # Out: the database, the uploads and two keys; in: the same four.
  @moves 8

  setup_all do
    root = Path.join(System.tmp_dir!(), "techat-killed-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(root) end)

    for name <- ["old", "new"] do
      dir = Path.join(root, name)
      File.mkdir_p!(Path.join(dir, "uploads/ab/cd"))
      {:ok, _, _} = Database.migrate(Path.join(dir, "techat.db"))
      # What else the folder holds tells the two apart.
      File.write!(Path.join(dir, "secret_key_base"), "the #{name} secret")
      File.write!(Path.join(dir, "push_keys.json"), ~s({"public_key": "#{name}"}))
    end

    name_room(Path.join(root, "old/techat.db"), "old")
    name_room(Path.join(root, "new/techat.db"), "new")
    archive = Path.join(root, "new.tar.gz")
    {:ok, _} = Backup.create(Path.join(root, "new"), archive)
    env = Path.join(root, "env")
    File.write!(env, :erlang.term_to_binary(Application.get_all_env(:techat)))
    %{root: root, archive: archive, env: env}
  end

  setup %{root: root} do
    dir = Path.join(root, "data")
    File.rm_rf!(dir)
    File.cp_r!(Path.join(root, "old"), dir)
    %{dir: dir}
  end

  defp name_room(db, name) do
    now = DateTime.to_iso8601(DateTime.utc_now())

    Database.with_repo(db, fn _ ->
      Techat.Repo.query!(
        "INSERT INTO rooms (name, slug, kind, inserted_at, updated_at) VALUES (?1, ?1, 'open', ?2, ?2)",
        [name, now]
      )
    end)
  end

  # Which data the folder holds: `:old` or `:new` for each part of it.
  defp holds(dir) do
    room =
      Database.with_repo(Path.join(dir, "techat.db"), fn _ ->
        assert %{rows: [["ok"]]} = Techat.Repo.query!("PRAGMA integrity_check")
        Techat.Repo.query!("SELECT name FROM rooms ORDER BY id DESC LIMIT 1").rows
      end)

    secret = File.read!(Path.join(dir, "secret_key_base"))
    push = File.read!(Path.join(dir, "push_keys.json"))

    for which <- ["old", "new"],
        found <- [[[which]] == room, secret =~ which, push =~ which],
        found,
        uniq: true,
        do: which
  end

  # Runs `call` in another operating system process, where `hook` stops it
  # after its nth move, by way of a line of shell with it as `"$@"`.
  defp start(shell, n, call, ctx) do
    code = """
    for {k, v} <- :erlang.binary_to_term(File.read!(#{inspect(ctx.env)})),
        do: Application.put_env(:techat, k, v)
    count = :counters.new(1, [])
    hook = fn _to ->
      :counters.add(count, 1, 1)
      if :counters.get(count, 1) == #{n} do
        IO.puts("paused " <> System.pid())
        Process.sleep(:infinity)
      end
    end
    {:ok, _} = #{call}
    IO.puts("finished")
    """

    paths = Enum.flat_map(:code.get_path(), &["-pa", List.to_string(&1)])
    elixir = System.find_executable("elixir")

    Port.open({:spawn_executable, "/bin/sh"}, [
      :binary,
      :exit_status,
      line: 1_000,
      args: ["-c", shell, "sh", elixir | paths] ++ ["-e", code]
    ])
  end

  # Stops `call` after its nth move, sends `signal` and waits until it is
  # gone. Its standard input is empty, as in a script. `:finished` when it
  # made fewer moves.
  defp end_with(signal, n, call, ctx) do
    port = start(~s(exec "$@" </dev/null), n, call, ctx)

    case next_line(port) do
      "finished" ->
        assert_receive {^port, {:exit_status, 0}}, 30_000
        :finished

      "paused " <> pid ->
        {_, 0} = System.cmd("kill", ["-#{signal}", pid])
        assert_receive {^port, {:exit_status, _}}, 30_000
        :ended
    end
  end

  defp next_line(port, seen \\ []) do
    receive do
      {^port, {:data, {_, "paused " <> _ = line}}} -> line
      {^port, {:data, {_, "finished"}}} -> "finished"
      {^port, {:data, {_, line}}} -> next_line(port, [line | seen])
      {^port, {:exit_status, status}} -> flunk("it ended with #{status}: #{inspect(seen)}")
    after
      60_000 -> flunk("no move after a minute: #{inspect(seen)}")
    end
  end

  defp restore(ctx),
    do:
      "Techat.Backup.restore(#{inspect(ctx.archive)}, #{inspect(ctx.dir)}, " <>
        "force: true, after_rename: hook)"

  for signal <- ["TERM", "INT", "KILL"] do
    test "#{signal} at any move: no server starts, and undoing brings the old data back", ctx do
      for n <- 1..@moves do
        assert end_with(unquote(signal), n, restore(ctx), ctx) == :ended
        assert {:error, sentence} = Backup.unfinished_restore(ctx.dir)
        assert sentence =~ "Run `techatctl restore --undo`"
        # The same to a server that has just taken the folder.
        {:ok, lock} = Techat.ServingLock.take(ctx.dir)
        assert Backup.unfinished_restore_here(ctx.dir) == {:error, sentence}
        Techat.FileLock.release(lock)
        assert {:ok, [_]} = Backup.undo(ctx.dir)
        assert Backup.unfinished_restore(ctx.dir) == :ok
        assert {n, holds(ctx.dir)} == {n, ["old"]}
      end

      assert end_with(unquote(signal), @moves + 1, restore(ctx), ctx) == :finished
      assert Backup.unfinished_restore(ctx.dir) == :ok
      assert holds(ctx.dir) == ["new"]
    end
  end

  test "no server starts from a restore's beginning, before anything moves, to its end", ctx do
    # It waits for its archive on standard input until told to go on.
    restore = "Techat.Backup.restore(:stdin, #{inspect(ctx.dir)}, force: true)"
    port = start(~s({ read -r _; cat "#{ctx.archive}"; } | "$@"), 0, restore, ctx)
    assert eventually(fn -> Techat.ServingLock.held?(ctx.dir) end, 30_000, 20)
    assert {:error, {reason, _}} = start_supervised({Techat.ServingLock, dir: ctx.dir})
    assert reason =~ "another techat server, or a restore, is using the data folder"

    Port.command(port, "\n")
    assert next_line(port) == "finished"
    assert_receive {^port, {:exit_status, 0}}, 30_000
    start_supervised!({Techat.ServingLock, dir: ctx.dir})
    assert holds(ctx.dir) == ["new"]
  end

  test "undoing it, killed at any move, is finished by undoing again", ctx do
    assert end_with("KILL", @moves, restore(ctx), ctx) == :ended
    undo = "Techat.Backup.undo(#{inspect(ctx.dir)}, after_rename: hook)"

    # Each time from where the last one was killed, one move further.
    moved =
      Enum.count(Stream.take_while(1..20, fn _ -> end_with("KILL", 1, undo, ctx) == :ended end))

    # Four set aside and four put back.
    assert moved == 8
    assert Backup.unfinished_restore(ctx.dir) == :ok
    assert holds(ctx.dir) == ["old"]
  end

  test "a command that opens the database is refused too, and the undo command works", ctx do
    data = System.get_env("TECHAT_DATA")
    System.put_env("TECHAT_DATA", ctx.dir)

    on_exit(fn ->
      if data, do: System.put_env("TECHAT_DATA", data), else: System.delete_env("TECHAT_DATA")
    end)

    assert end_with("KILL", 1, restore(ctx), ctx) == :ended
    refute File.exists?(Path.join(ctx.dir, "techat.db"))

    for command <- [["members", "list"], ["migrate"], ["outbound", "status"]] do
      assert {1, :stderr, "A restore was cut short" <> _} = Techat.Release.outcome(command)
    end

    refute File.exists?(Path.join(ctx.dir, "techat.db"))
    assert {0, :stdio, text} = Techat.Release.outcome(["restore", "--undo"])
    assert text =~ "put back as it was"
    assert holds(ctx.dir) == ["old"]

    assert {0, :stdio, "No restore was cut short" <> _} =
             Techat.Release.outcome(["restore", "--undo"])
  end
end
