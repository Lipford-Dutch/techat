defmodule Techat.RestoreKilledTest do
  @moduledoc """
  A restore, and the undoing of one, ended by a real signal at every move:
  the data folder is then all old or all new, and says so itself whenever it
  is neither.

  Not `async`: it starts one Erlang VM after another. Each test has a folder of
  its own, and what it started ends with it, also when it fails or runs out of
  time.
  """
  use ExUnit.Case, async: false

  import TechatWeb.ConnCase, only: [eventually: 3]

  alias Techat.Backup
  alias Techat.Backup.Database

  # Out: the database, the uploads and two keys; in: the same four.
  @moves 8

  setup_all do
    root = folder()

    for name <- ["old", "new"] do
      dir = Path.join(root, name)
      File.mkdir_p!(Path.join(dir, "uploads/ab/cd"))
      {:ok, _, _} = Database.migrate(Path.join(dir, "techat.db"))
      # What else the folder holds tells the two apart.
      File.write!(
        Path.join(dir, "secret_key_base"),
        String.duplicate("the #{name} secret ", 5) <> "end"
      )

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

  setup %{root: shared} do
    root = folder()
    for name <- ["old", "new"], do: File.cp_r!(Path.join(shared, name), Path.join(root, name))
    dir = Path.join(root, "data")
    File.cp_r!(Path.join(root, "old"), dir)
    %{root: root, dir: dir}
  end

  # Not named by `System.unique_integer/1`, which another run could have too.
  defp folder do
    name = "techat-killed-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    root = Path.join(System.tmp_dir!(), name)
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf!(root) end)
    root
  end

  # `Port.open/2`, for a program that must not outlive the test. A port's
  # program leads a process group, which holds what it starts as well.
  defp open(program, opts) do
    port = Port.open({:spawn_executable, program}, opts)

    with {:os_pid, pid} <- Port.info(port, :os_pid) do
      on_exit(fn -> end_group(pid) end)
    end

    port
  end

  # Ends a program and what it started, and fails when something still runs.
  # Dash takes no `--` after `-KILL`, and bash 3.2 needs one after `-s KILL`.
  # What it answers says too little: it is an error too when all had ended.
  defp end_group(pid) do
    {said, _} = System.cmd("/bin/sh", ["-c", "kill -s KILL -- -#{pid}"], stderr_to_stdout: true)

    assert eventually(fn -> running(pid) == [] end, 5_000, 100),
           "still running in group #{pid}: #{inspect(running(pid))}; kill said: #{said}"
  end

  # The processes in a group, without those that have ended and that nobody has
  # asked about yet.
  defp running(group) do
    {all, 0} = System.cmd("ps", ~w(-A -o pgid= -o stat= -o pid= -o args=))

    for line <- String.split(all, "\n", trim: true),
        [pgid, stat, process] = String.split(line, ~r/\s+/, trim: true, parts: 3),
        pgid == to_string(group) and not String.starts_with?(stat, "Z"),
        do: process
  end

  test "what a test leaves running ends with it, and what that started" do
    script = "sleep 600 & echo paused $!; wait"
    port = open("/bin/sh", [:binary, :exit_status, line: 100, args: ["-c", script]])
    {:os_pid, pid} = Port.info(port, :os_pid)
    "paused " <> _ = next_line(port)
    assert length(running(pid)) == 2
    end_group(pid)
    assert_receive {^port, {:exit_status, 137}}, 5_000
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

  # A script that runs `call`, with a `hook` that says so and waits for ever
  # after the nth move.
  defp code(n, call, ctx) do
    """
    System.put_env("TECHAT_DATA", #{inspect(ctx.dir)})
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
  end

  # Runs `call` in another operating system process, where `hook` stops it
  # after its nth move, by way of a line of shell with it as `"$@"`.
  defp start(shell, n, call, ctx) do
    paths = Enum.flat_map(:code.get_path(), &["-pa", List.to_string(&1)])
    elixir = System.find_executable("elixir")

    open("/bin/sh", [
      :binary,
      :exit_status,
      :stderr_to_stdout,
      line: 1_000,
      args: ["-c", shell, "sh", elixir | paths] ++ ["-e", code(n, call, ctx)]
    ])
  end

  # Stops `call` after its nth move, sends `signal` and waits until it is
  # gone. Its standard input is empty, as in a script. `:finished` when it
  # made fewer moves.
  defp end_with(signal, n, call, ctx, tell \\ nil) do
    port = start(~s(exec "$@" </dev/null), n, call, ctx)

    case next_line(port) do
      "finished" ->
        assert_receive {^port, {:exit_status, 0}}, 30_000
        :finished

      "paused " <> pid ->
        {_, 0} = System.cmd("kill", ["-#{signal}", pid])
        assert_receive {^port, {:exit_status, status}}, 30_000
        if tell == :status, do: {:ended, status, said(port)}, else: :ended
    end
  end

  defp said(port) do
    receive do
      {^port, {:data, {_, line}}} -> line <> said(port)
    after
      0 -> ""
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
        assert Backup.unfinished_restore(ctx.dir) == {:error, sentence}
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
    assert reason =~ "a restore is running on the data folder"

    Port.command(port, "\n")
    assert next_line(port) == "finished"
    assert_receive {^port, {:exit_status, 0}}, 30_000
    start_supervised!({Techat.ServingLock, dir: ctx.dir})
    assert holds(ctx.dir) == ["new"]
  end

  # A server in its own process, as a release starts it: it reads its
  # configuration, waits for a line, and starts.
  defp server(ctx) do
    {:ok, socket} = :gen_tcp.listen(0, [])
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)

    code = """
    System.put_env(%{"TECHAT_DATA" => #{inspect(ctx.dir)}, "PHX_SERVER" => "true", "PORT" => "#{port}"})
    System.delete_env("SECRET_KEY_BASE")
    env = [techat: :erlang.binary_to_term(File.read!(#{inspect(ctx.env)}))]
    config = Config.Reader.read!("config/runtime.exs", env: :prod)
    for {k, v} <- Config.Reader.merge(env, config)[:techat], do: Application.put_env(:techat, k, v)
    IO.puts("paused " <> System.pid())
    IO.read(:line)
    {:ok, _} = Application.ensure_all_started(:techat)
    IO.puts("finished")
    """

    paths = Enum.flat_map(:code.get_path(), &["-pa", List.to_string(&1)])

    port =
      open(System.find_executable("elixir"), [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        line: 1_000,
        args: paths ++ ["-e", code]
      ])

    "paused " <> _ = next_line(port)
    port
  end

  # Lets it start; the lines it ends with when it refuses.
  defp refused(port) do
    Port.command(port, "\n")
    assert_receive {^port, {:exit_status, 1}}, 60_000
    lines(port)
  end

  defp lines(port) do
    receive do
      {^port, {:data, {_, line}}} -> [line | lines(port)]
    after
      0 -> []
    end
  end

  test "a server that read its key before a restore finished does not start with it", ctx do
    port = server(ctx)
    assert {:ok, _} = Backup.restore(ctx.archive, ctx.dir, force: true)

    assert [line] = Enum.filter(refused(port), &(&1 =~ "refused"))
    assert line =~ "techat: refused: the key that signs cookies"
    assert line =~ "Start techat again."
    assert holds(ctx.dir) == ["new"]
  end

  test "a refused server writes nothing, wherever the restore was cut short", ctx do
    for n <- 1..@moves do
      File.rm_rf!(ctx.dir)
      File.cp_r!(Path.join(ctx.root, "old"), ctx.dir)
      assert end_with("KILL", n, restore(ctx), ctx) == :ended
      before = tree(ctx.dir)
      assert List.last(refused(server(ctx))) =~ "techat: refused: A restore was cut short"
      assert {n, tree(ctx.dir)} == {n, before}
    end
  end

  test "a lock file the server cannot use is one sentence and exit status 1", ctx do
    for {lock, mode} <- [
          {"restore.lock", 0o000},
          {"serving.lock", 0o000},
          {"serving.lock", 0o444}
        ] do
      path = Path.join(ctx.dir, lock)
      File.write!(path, "")
      File.chmod!(path, mode)
      assert ["techat: refused: the lock file " <> said] = refused(server(ctx))
      assert said =~ path
      File.chmod!(path, 0o644)
    end
  end

  defp tree(dir) do
    for path <- Path.wildcard(Path.join(dir, "**"), match_dot: true),
        File.regular?(path),
        # A lock's own files say nothing about the data.
        not (Path.basename(path) =~ ".lock"),
        do: {path, File.read!(path)}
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

    # Every command there is, but those that open no database.
    {_, _, usage} = Techat.Release.outcome(["help"])
    listed = for [_, name] <- Regex.scan(~r/^ {2,4}([a-z][a-z-]+) /m, usage), uniq: true, do: name
    commands = listed -- ["help", "version", "restore", "backup"]
    assert length(commands) > 8
    {:ok, restoring} = Techat.RestoreLock.take(ctx.dir)

    for command <- commands do
      assert {1, :stderr, "A restore is running" <> _} = Techat.Release.outcome([command])
    end

    assert {1, :stderr, "No backup was made: a restore is running" <> _} =
             Techat.Release.outcome(["backup", Path.join(ctx.root, "during.tar.gz")])

    Techat.FileLock.release(restoring)
    assert end_with("KILL", 1, restore(ctx), ctx) == :ended
    refute File.exists?(Path.join(ctx.dir, "techat.db"))

    for command <- commands do
      assert {1, :stderr, "A restore was cut short" <> _} = Techat.Release.outcome([command])
    end

    refute File.exists?(Path.join(ctx.dir, "techat.db"))
    assert {0, :stdio, text} = Techat.Release.outcome(["restore", "--undo"])
    assert text =~ "put back as it was"
    assert holds(ctx.dir) == ["old"]

    assert {0, :stdio, "No restore was cut short" <> _} =
             Techat.Release.outcome(["restore", "--undo"])
  end

  test "the key that signs cookies is the one on disk, after undoing and after finishing", ctx do
    for {n, which} <- Enum.map(1..@moves, &{&1, "old"}) ++ [{@moves + 1, "new"}] do
      ended = end_with("KILL", n, restore(ctx), ctx)

      if ended == :ended do
        assert {:error, _} = Backup.unfinished_restore(ctx.dir)
        assert {:ok, [_]} = Backup.undo(ctx.dir)
      end

      assert Backup.unfinished_restore(ctx.dir) == :ok
      key = File.read!(Path.join(ctx.dir, "secret_key_base"))
      assert {n, key} == {n, File.read!(Path.join([ctx.root, which, "secret_key_base"]))}
      # This start and the one after it.
      for _ <- 1..2, do: assert({n, server_key(ctx.dir)} == {n, key})
    end
  end

  # The key a server started on `dir` signs cookies with.
  defp server_key(dir) do
    names = ["TECHAT_DATA", "PHX_SERVER", "SECRET_KEY_BASE"]
    before = Map.new(names, &{&1, System.get_env(&1)})
    System.put_env(%{"TECHAT_DATA" => dir, "PHX_SERVER" => "true", "SECRET_KEY_BASE" => nil})

    try do
      config = Config.Reader.read!("config/runtime.exs", env: :prod)
      key = config[:techat][TechatWeb.Endpoint][:secret_key_base]
      assert Techat.SecretKey.settle(config[:techat][:secret_key_file], key) == :ok
      key
    after
      System.put_env(before)
    end
  end

  test "SIGTERM is not taken for success, whatever the restore had done", ctx do
    call = "Techat.Release.stoppable(fn -> #{restore(ctx)} end)"

    for n <- 1..@moves do
      assert {:ended, 143, said} = end_with("TERM", n, call, ctx, :status)
      assert said =~ "techatctl was stopped before it finished. The restore did not finish"
      assert said =~ "Run `techatctl restore --undo`"
      assert {:ok, [_]} = Backup.undo(ctx.dir)
      assert holds(ctx.dir) == ["old"]
    end
  end

  test "SIGTERM ends a restore that waits for its archive on standard input at once", ctx do
    restore = "Techat.Backup.restore(:stdin, #{inspect(ctx.dir)}, force: true)"
    # The input stays open, and nothing comes.
    port = start(~s(exec "$@"), 0, "Techat.Release.stoppable(fn -> #{restore} end)", ctx)
    assert eventually(fn -> Techat.ServingLock.held?(ctx.dir) end, 30_000, 20)

    waiting = fn ->
      Path.wildcard(Path.join(ctx.dir, ".restore-*/backup.tar.gz"), match_dot: true)
    end

    assert eventually(fn -> waiting.() != [] end, 30_000, 20)
    {:os_pid, pid} = Port.info(port, :os_pid)
    {_, 0} = System.cmd("kill", ["-TERM", "#{pid}"])

    # Its input ends only with the port, which this test keeps open.
    assert_receive {^port, {:exit_status, 143}}, 10_000
    assert said(port) =~ "techatctl was stopped before it finished. The data folder is complete"
    assert holds(ctx.dir) == ["old"]
  end

  # As a backup does whose reader has stopped reading: nothing but the end of
  # the VM ends such a call.
  test "SIGTERM ends a command inside a system call that does not return", ctx do
    pipe = Path.join(ctx.root, "nobody-writes-#{System.unique_integer([:positive])}")
    {_, 0} = System.cmd("mkfifo", [pipe])

    wait = """
    (IO.puts("paused " <> System.pid())
    {:ok, file} = File.open(#{inspect(pipe)}, [:read, :write, :raw])
    :file.read(file, 1))
    """

    call = "Techat.Release.stoppable(fn -> #{wait} end, [\"backup\", \"-\"])"
    port = start(~s(exec "$@"), 0, call, ctx)
    "paused " <> pid = next_line(port)
    # It is in the call a moment after it says so.
    Process.sleep(200)
    {_, 0} = System.cmd("kill", ["-TERM", pid])
    assert_receive {^port, {:exit_status, 143}}, 10_000

    assert said(port) =~
             "techatctl was stopped before it finished. Do not use what it wrote; run the backup again."
  end

  # `techatctl` itself, with a `bin/techat` beside it that starts the VM as
  # the release's does, and the file of code that runs there.
  defp techatctl(ctx) do
    bin = Path.join(ctx.root, "bin")
    File.mkdir_p!(bin)
    ctl = Path.join(bin, "techatctl")
    File.cp!("rel/overlays/bin/techatctl", ctl)
    paths = Enum.map_join(:code.get_path(), " ", &"-pa '#{&1}'")
    code = Path.join(bin, "code.exs")
    elixir = System.find_executable("elixir")
    File.write!(Path.join(bin, "techat"), "#!/bin/sh\nexec '#{elixir}' #{paths} '#{code}'\n")
    File.chmod!(Path.join(bin, "techat"), 0o755)
    {ctl, code}
  end

  # `techatctl backup -` with more in it than a pipe holds, or it would all be
  # written before a reader leaves. Returns a function that runs it with its
  # output going where the shell is told, and returns what it said and its status.
  defp backup_to(ctx) do
    {ctl, code} = techatctl(ctx)

    File.write!(code, """
    for {k, v} <- :erlang.binary_to_term(File.read!(#{inspect(ctx.env)})),
        do: Application.put_env(:techat, k, v)

    Techat.Release.main(["backup", "-"])
    """)

    File.write!(Path.join(ctx.dir, "push_keys.json"), :crypto.strong_rand_bytes(1_000_000))

    run = fn then_to ->
      script = ~s({ /bin/sh "$0" backup - 2>"$1/said"; echo $? >"$1/status"; } #{then_to})

      {_, _} =
        System.cmd("/bin/sh", ["-c", script, ctl, ctx.root], env: [{"TECHAT_DATA", ctx.dir}])

      {File.read!(Path.join(ctx.root, "said")), File.read!(Path.join(ctx.root, "status"))}
    end

    {ctl, run}
  end

  defp whole_backup?(file) do
    assert {:ok, names, _} = Backup.Archive.entries(file)
    "push_keys.json" in names
  end

  test "a backup that is not read to its end says so, and one that is ends well (#237)", ctx do
    {ctl, run} = backup_to(ctx)

    assert run.("| head -c 10 >/dev/null") ==
             {"The backup was not read to its end, so it is not complete.\n", "1\n"}

    assert {"Backed up " <> _, "0\n"} = run.(~s(| cat >"$1/read.tar.gz"))
    assert whole_backup?(Path.join(ctx.root, "read.tar.gz"))

    # Linux has a file that is always full, and opens a pipe anew by its name,
    # which can be refused (#241).
    if File.exists?("/dev/full") do
      assert run.(">/dev/full") ==
               {"No backup was made: standard output could not be written (enospc).\n", "1\n"}

      script =
        ~s(mkfifo "$1/pipe"; exec 5<>"$1/pipe"; chmod 400 "$1/pipe"; /bin/sh "$0" backup - 2>&1 >&5)

      assert System.cmd("/bin/sh", ["-c", script, ctl, ctx.root], env: [{"TECHAT_DATA", ctx.dir}]) ==
               {"No backup was made: standard output could not be opened (eacces); " <>
                  "give a file name instead.\n", 1}
    end

    # Nothing is left behind in the data folder.
    assert Path.wildcard(Path.join(ctx.dir, ".backup-*"), match_dot: true) == []
  end

  # On Linux, opening a file by the name /dev/stdout begins it anew.
  test "a backup goes into a file as the shell opened it (#247)", ctx do
    {ctl, run} = backup_to(ctx)
    file = Path.join(ctx.root, "file")

    # What `Techat.Backup` calls for this is not documented in Erlang.
    assert Code.ensure_loaded?(:prim_file)

    assert function_exported?(:prim_file, :file_desc_to_ref, 2),
           "this Erlang has no :prim_file.file_desc_to_ref/2; Techat.Backup needs another way"

    assert {"Backed up " <> _, "0\n"} = run.(~s(>"$1/file"))
    assert whole_backup?(file)

    # After what it held.
    File.write!(file, "as it was")
    assert {"Backed up " <> _, "0\n"} = run.(~s(>>"$1/file"))
    assert "as it was" <> archive = File.read!(file)
    File.write!(file, archive)
    assert whole_backup?(file)

    # Between what else the shell sends there.
    script = ~s({ echo before; /bin/sh "$0" backup - 2>/dev/null; echo after; } >"$1")
    env = [env: [{"TECHAT_DATA", ctx.dir}]]
    {"", 0} = System.cmd("/bin/sh", ["-c", script, ctl, file], env)
    assert "before\n" <> rest = File.read!(file)
    assert String.ends_with?(rest, "after\n")
    File.write!(file, binary_part(rest, 0, byte_size(rest) - byte_size("after\n")))
    assert whole_backup?(file)

    # With its own message, which used to land on the start of the backup.
    script = ~s(/bin/sh "$0" backup - >"$1" 2>&1)
    {"", 0} = System.cmd("/bin/sh", ["-c", script, ctl, file], env)
    assert File.read!(file) =~ "Backed up "
    File.write!(Path.join(ctx.root, "new/push_keys.json"), "{}")
    assert {:ok, _} = Backup.restore(file, Path.join(ctx.root, "new"), force: true)

    assert File.read!(Path.join(ctx.root, "new/push_keys.json")) ==
             File.read!(Path.join(ctx.dir, "push_keys.json"))

    # Open for reading only, whether or not the user may write to it.
    for mode <- [0o600, 0o400] do
      File.rm(file)
      File.write!(file, "as it was")
      File.chmod!(file, mode)

      assert run.(~s(1<"$1/file")) ==
               {"No backup was made: standard output is open for reading only; " <>
                  "give a file name instead.\n", "1\n"}

      assert File.read!(file) == "as it was"
    end

    assert Path.wildcard(Path.join(ctx.dir, ".backup-*"), match_dot: true) == []
  end

  test "of two backups that `>>` put in one file, `restore` takes the one it is told", ctx do
    {ctl, _run} = backup_to(ctx)
    code = Path.join(ctx.root, "bin/code.exs")
    file = Path.join(ctx.root, "all.tar.gz")
    env = [env: [{"TECHAT_DATA", ctx.dir}]]

    # The message goes there too, as it does from many a crontab.
    for day <- ["one", "two"] do
      File.write!(Path.join(ctx.dir, "secret_key_base"), day)
      script = ~s(/bin/sh "$0" backup - >>"$1" 2>&1)
      assert {"", 0} = System.cmd("/bin/sh", ["-c", script, ctl, file], env)
    end

    File.write!(Path.join(ctx.dir, "secret_key_base"), "now")
    backup = File.read!(code)

    restore = fn flags ->
      args = inspect(["restore", "-", "--force" | flags])
      File.write!(code, String.replace(backup, ~s(["backup", "-"]), args))
      script = ~s(/bin/sh "$0" restore - <"$1" 2>&1)
      {said, status} = System.cmd("/bin/sh", ["-c", script, ctl, file], env)
      {said, status, File.read!(Path.join(ctx.dir, "secret_key_base"))}
    end

    assert {"Nothing was restored: this file holds 2 backups" <> rest, 1, "now"} = restore.([])
    assert rest =~ "--backup 2 for the last"
    assert {"Restored " <> _, 0, "one"} = restore.(["--backup", "1"])
    assert {"Restored " <> _, 0, "two"} = restore.(["--backup", "2"])
  end

  # A limit on how large a file may get stops a write as a full disk does.
  # `scripts/docker-check.sh` has a disk that is really full.
  test "a restore that cannot write what it reads changes nothing and leaves nothing", ctx do
    {ctl, run} = backup_to(ctx)
    file = Path.join(ctx.root, "all.tar.gz")
    for _ <- 1..2, do: assert({_, "0\n"} = run.(~s(>>"$1/all.tar.gz")))
    code = Path.join(ctx.root, "bin/code.exs")
    backup = File.read!(code)

    look = fn ->
      for path <- Path.wildcard(Path.join(ctx.dir, "**"), match_dot: true),
          File.regular?(path) and Path.extname(path) != ".lock",
          do: {path, File.read!(path)}
    end

    before = look.()

    # In blocks of 512 or 1,024 bytes, by the shell: less than one backup.
    for {args, said} <- [
          {["-"], "standard input could not be read (efbig)"},
          {["-", "--backup", "2"], "standard input could not be read (efbig)"},
          {[file, "--backup", "2"], "the backup could not be copied out of the file (efbig)"}
        ] do
      File.write!(
        code,
        String.replace(backup, ~s(["backup", "-"]), inspect(["restore" | args] ++ ["--force"]))
      )

      script = ~s(trap '' XFSZ; ulimit -f 600; /bin/sh "$0" restore - <"$1" 2>&1)
      env = [env: [{"TECHAT_DATA", ctx.dir}]]

      assert System.cmd("/bin/sh", ["-c", script, ctl, file], env) ==
               {"Nothing was restored: #{said}.\n", 1}

      assert look.() == before
      assert Path.wildcard(Path.join(ctx.dir, ".restore-*"), match_dot: true) == []
    end
  end

  # What is right differs by system. Linux opens a pipe anew by its name, and
  # that one waits, so the backup is whole. macOS gives the same one again, which
  # does not wait: a write is refused with `eagain`, and the backup fails and
  # says so. It did that in 1.5.3 too.
  test "a backup into a pipe that does not wait for its reader is whole or fails (#247)", ctx do
    {ctl, _run} = backup_to(ctx)
    file = Path.join(ctx.root, "read.tar.gz")
    out = python(ctx, "slow_pipe.py", [file, "/bin/sh", ctl, "backup", "-"])

    if :os.type() == {:unix, :darwin} do
      assert out ==
               "status 1\nNo backup was made: standard output could not be written (eagain).\n"
    else
      assert "status 0\nBacked up " <> _ = out
      assert whole_backup?(file)
    end
  end

  # At a real terminal, as `owner` waits for a password.
  for how <- ["ctrl-c", "term"] do
    test "a command that waits for typing ends on #{how}, and what was typed is gone", ctx do
      {ctl, code} = techatctl(ctx)

      File.write!(code, """
      Techat.Release.stoppable(fn ->
        IO.puts("ready")
        IO.read(:stdio, :line)
      end, ["owner"])
      """)

      out = python(ctx, "at_a_terminal.py", [unquote(how), "/bin/sh", ctl, "owner"])
      assert out =~ "status 143\n"
      assert out =~ "techatctl was stopped before it finished."
      refute out =~ "BREAK"
      refute out =~ "half-a-secret"
      # The terminal itself is as it was.
      assert out =~ "as before True"
      assert out =~ "left b''"
    end
  end

  # Like `techatctl(ctx)`, with a shell script in place of the VM.
  defp techatctl(ctx, script) do
    {ctl, _code} = techatctl(ctx)
    File.write!(Path.join(ctx.root, "bin/techat"), "#!/bin/sh\n" <> script)
    ctl
  end

  # A signal while the VM makes its threads has it abort. The stand-in asks for
  # the stop itself.
  test "a command whose VM aborts on a stop was stopped, and any other abort is told as it is",
       ctx do
    run = fn script, command ->
      ctl = techatctl(ctx, "ulimit -c 0\n" <> script)
      env = [{"TECHAT_DATA", ctx.dir}]
      System.cmd("/bin/sh", [ctl, command], env: env, stderr_to_stdout: true)
    end

    on_stop = """
    trap 'kill -ABRT $$' TERM
    kill -TERM $PPID
    while :; do sleep 0.05; done
    """

    said = "techatctl was stopped before it finished.\n"
    assert run.(on_stop, "migrate") == {said, 143}

    assert run.(on_stop, "restore") ==
             {said <> "Run `techatctl restore --undo`, then the restore again.\n", 143}

    assert run.("kill -ABRT $$", "migrate") == {"", 134}
  end

  defp python(ctx, script, args) do
    assert {out, 0} = ctx |> open_python(script, args) |> all()
    out
  end

  defp open_python(ctx, script, args) do
    script = Path.expand("../support/#{script}", __DIR__)
    # Its own files go into the test's folder too, and none beside the script.
    env = [
      {~c"TECHAT_DATA", to_charlist(ctx.dir)},
      {~c"TMPDIR", to_charlist(ctx.root)},
      {~c"PYTHONDONTWRITEBYTECODE", ~c"1"}
    ]

    opts = [:binary, :exit_status, :stderr_to_stdout, env: env, args: [script | args]]
    "python3" |> System.find_executable() |> open(opts)
  end

  # These give the command a session of its own, which `end_group/1` does not
  # reach. The command here goes on until it is killed.
  for {script, before, rest} <- [
        {"at_a_terminal.py", ["term", "/bin/sh"], ["owner"]},
        {"background_job.py", ["bash"], []},
        {"closed_ends.py", ["/bin/sh"], []},
        {"stuck_output.py", ["never", "/bin/sh"], ["owner"]}
      ] do
    test "what #{script} started ends with it, also when it is killed", ctx do
      goes_on = Path.join(ctx.root, "goes_on")

      File.write!(goes_on, """
      trap '' HUP INT PIPE TERM; touch '#{ctx.root}/running'; echo ready
      while :; do sleep 0.1; done
      """)

      port = open_python(ctx, unquote(script), unquote(before) ++ [goes_on | unquote(rest)])
      {:os_pid, pid} = Port.info(port, :os_pid)
      assert eventually(fn -> File.exists?(Path.join(ctx.root, "running")) end, 10_000, 20)
      started = started_by(pid)
      assert started != []
      end_group(pid)
      left = fn -> for {process, _} <- processes(), process in started, do: process end
      assert eventually(fn -> left.() == [] end, 8_000, 50), "still running: #{inspect(left.())}"
    end
  end

  test "a session that is given the number of one that is over goes on", ctx do
    assert python(ctx, "given_again.py", []) == "while it runs True\nonce it is over False\n"
  end

  # Every process that runs, and the one that started it.
  defp processes do
    {all, 0} = System.cmd("ps", ~w(-A -o pid= -o ppid= -o stat=))

    for line <- String.split(all, "\n", trim: true),
        [pid, parent, stat] = String.split(line),
        not String.starts_with?(stat, "Z"),
        do: {String.to_integer(pid), String.to_integer(parent)}
  end

  defp started_by(pid, all \\ processes()) do
    for {child, ^pid} <- all, one <- [child | started_by(child, all)], do: one
  end

  # All that `port` says, and the status it ends with.
  defp all(port, said \\ "") do
    receive do
      {^port, {:data, more}} -> all(port, said <> more)
      {^port, {:exit_status, status}} -> {said, status}
    end
  end

  # The shell reads what is typed while the job runs.
  for shell <- ["bash", "zsh"], System.find_executable(shell) do
    test "a command stopped in the background leaves #{shell} its terminal", ctx do
      ctl = techatctl(ctx, "trap 'exit 101' TERM; echo ready >&2; while :; do sleep 0.1; done")
      out = python(ctx, "background_job.py", [unquote(shell), ctl])
      assert out =~ "job ended True\n"
      assert out =~ "typed line ran True\n"
      assert out =~ "other job runs True\n"
    end
  end

  # As a VM does that has not set up its signals yet.
  test "a signal the VM loses as it starts is sent again", ctx do
    ctl =
      techatctl(ctx, "trap '' TERM; echo paused here; sleep 1; trap 'exit 101' TERM; echo finished
        while :; do sleep 0.1; done")

    port = open_ctl(ctx, ctl)
    assert next_line(port) == "paused here"
    signal(port)
    assert next_line(port) == "finished"
    assert_receive {^port, {:exit_status, 143}}, 5_000
  end

  # A system's `sh` may be any of these. On macOS the first bash is 3.2.
  @shells ["/bin/bash", "/bin/dash", System.find_executable("bash")]
          |> Enum.filter(&(&1 && File.exists?(&1)))
          |> Enum.uniq_by(&File.stat!(&1).inode)

  for shell <- @shells do
    test "a stop at any moment of the start of a command counts (#{shell} as sh)", ctx do
      {ctl, code} = techatctl(ctx)
      sh = as_sh(ctx, unquote(shell))

      File.write!(code, """
      Techat.Release.stoppable(fn -> IO.read(:stdio, :line) end, ["owner"])
      """)

      for delay <- 0..600//40 do
        port = open_ctl(ctx, ctl, sh)
        Process.sleep(delay)
        signal(port)
        assert_receive {^port, {:exit_status, status}}, 9_000, "lost after #{delay} ms"
        assert {delay, status} == {delay, 143}
      end
    end

    # What this is for is a fault of bash 5.2, the `sh` of Ubuntu 24.04: without
    # the change, 2,000 stops find it there. Another shell gets fewer stops, and
    # says so. Bash 3 is where the script hands itself over to dash, which every
    # macOS techat supports has; with no dash it gets none and is skipped.
    {version, 0} = System.cmd(shell, ["-c", ~s(echo "$BASH_VERSION")])

    version = String.trim(version)
    bash3_to_dash? = String.starts_with?(version, "3.") and File.exists?("/bin/dash")

    {stops, why} =
      case version do
        "5.2" <> _ -> {2000, nil}
        bash when bash3_to_dash? -> {200, "200 and not 2,000, as bash #{bash} hands over to dash"}
        "3." <> _ = bash -> {0, "not run, as it is bash #{bash} and there is no /bin/dash"}
        "" -> {200, "200 and not 2,000, as it is not bash"}
        bash -> {200, "200 and not 2,000, as it is bash #{bash}"}
      end

    why =
      why &&
        "Stops in the first milliseconds, #{shell} as sh: #{why} and the fault is bash 5.2's."

    if stops == 0 do
      # ExUnit counts it as skipped, but does not say why.
      IO.puts(why)
      @tag skip: why
    end

    test "a stop in the script's first milliseconds counts (#{shell} as sh)", ctx do
      IO.write(unquote(if why, do: "\n#{why}\n", else: ""))
      ctl = techatctl(ctx, ~s(: >"$BEGAN"; trap 'exit 101' TERM; while :; do sleep 0.02; done))
      out = python(ctx, "early_stops.py", [unquote(shell), ctl, unquote("#{stops}")])
      assert out == "some came before the start\n"
    end

    if bash3_to_dash? do
      test "techatctl hands itself over to dash (#{shell} as sh)", ctx do
        ctl = techatctl(ctx, "ps -o args= -p $PPID; exit 100")
        env = [{"TECHAT_DATA", ctx.dir}]
        sh = as_sh(ctx, unquote(shell))
        assert System.cmd(sh, [ctl, "migrate"], env: env) == {"/bin/dash #{ctl} migrate\n", 0}
      end
    end

    test "techatctl finds its folder however it is called (#{shell} as sh)", ctx do
      sh = as_sh(ctx, unquote(shell))
      techatctl(ctx, ~s|echo "$0 in $(pwd -P)"; exit 100|)
      root = Path.join(ctx.root, "an install")
      File.rm_rf!(root)
      File.mkdir_p!(root)
      File.cp_r!(Path.join(ctx.root, "bin"), Path.join(root, "bin"))
      File.rm(Path.join(ctx.root, "linked"))
      File.ln_s!(root, Path.join(ctx.root, "linked"))

      for {from, path, found} <- [
            {"/", Path.join(root, "bin/techatctl"), Path.join(root, "bin/techat")},
            {root, "bin/techatctl", Path.join(root, "bin/techat")},
            {root, "./bin/techatctl", Path.join(root, "./bin/techat")},
            {ctx.root, "an install/bin/techatctl", Path.join(root, "bin/techat")},
            {Path.join(root, "bin"), "techatctl", Path.join(root, "bin/techat")},
            {ctx.root, "linked/bin/techatctl", Path.join(ctx.root, "linked/bin/techat")}
          ] do
        env = [{"TECHAT_DATA", ctx.dir}]
        assert {out, 0} = System.cmd(sh, [path, "migrate"], cd: from, env: env)
        [called, in_folder] = String.split(String.trim(out), " in ")
        assert Path.type(called) == :absolute
        assert File.stat!(called).inode == File.stat!(found).inode
        # The command itself still runs where the person is.
        assert File.stat!(in_folder).inode == File.stat!(from).inode
      end
    end

    # The shell itself may have something to say of the processes it started.
    test "every stop ends, and only the command is heard (#{shell} as sh)", ctx do
      ctl =
        techatctl(ctx, """
        if [ "${IGNORES:-}" ]; then trap '' TERM; touch "$TECHAT_DATA/ready"; exec sleep 600; fi
        trap 'exit 101' TERM; touch "$TECHAT_DATA/ready"; while :; do sleep 0.05; done
        """)

      out = python(ctx, "stops_by_shell.py", [unquote(shell), ctl, "40"])
      assert out == "quiet 0\nunread 0\nlast word 0\n"
    end

    test "what goes wrong is still said (#{shell} as sh)", ctx do
      sh = as_sh(ctx, unquote(shell))
      ctl = techatctl(ctx, "echo 'the command says why' >&2; exit 1")
      run = &System.cmd(sh, [ctl, "owner"], env: [{"TECHAT_DATA", &1}], stderr_to_stdout: true)

      assert run.(ctx.dir) == {"the command says why\n", 1}
      assert {"TECHAT_DATA is not set" <> _, 1} = run.(nil)
      File.rm!(Path.join(ctx.root, "bin/techat"))
      # 127, or 1 from bash 3.2.
      assert {out, status} = run.(ctx.dir)
      assert status in [1, 127]
      assert out =~ "bin/techat: "
    end

    # Closed by whoever started it, as in `techatctl ... 2>&-`.
    test "a closed input or output changes nothing (#{shell} as sh)", ctx do
      ctl =
        techatctl(ctx, """
        trap 'exit 101' TERM
        echo out; echo err >&2; read -r _
        touch "$TECHAT_DATA/ready"
        for _ in 1 2 3 4 5 6 7 8 9 10 $ENDS; do sleep 0.05; done
        exit "${ENDS:-100}"
        """)

      out = python(ctx, "closed_ends.py", [unquote(shell), ctl])

      assert out ==
               Enum.map_join(["0", "1", "2", "0 1 2"], fn fds ->
                 "closed #{fds}: done 0, failed 3, stopped 143, left behind 0\n"
               end)
    end

    test "a backup to a closed output is refused (#{shell} as sh)", ctx do
      sh = as_sh(ctx, unquote(shell))
      ctl = techatctl(ctx, "touch \"$TECHAT_DATA/began\"; exit 100")
      env = [{"TECHAT_DATA", ctx.dir}]
      args = ["-c", "exec \"$0\" \"$@\" >&-", sh, ctl, "backup"]

      assert {"Standard output is closed" <> _, 1} =
               System.cmd("/bin/sh", args ++ ["-"], env: env, stderr_to_stdout: true)

      refute File.exists?(Path.join(ctx.dir, "began"))
      assert {"", 0} = System.cmd("/bin/sh", args ++ ["file"], env: env, stderr_to_stdout: true)
    end

    test "any signal that would end the script ends the command first (#{shell} as sh)", ctx do
      ctl =
        techatctl(ctx, """
        trap 'touch "$TECHAT_DATA/ended"; exit 101' TERM; touch "$TECHAT_DATA/ready"
        for _ in #{String.duplicate("x ", 200)}; do sleep 0.05; done
        """)

      signals = ~w(HUP INT QUIT ABRT PIPE ALRM TERM USR1 USR2 XCPU XFSZ VTALRM PROF)
      out = python(ctx, "every_signal.py", [unquote(shell), ctl | signals])
      assert out == "tried 13\n"
    end

    test "with TECHAT_CTL_DEBUG an ordinary command is as quiet (#{shell} as sh)", ctx do
      ctl = techatctl(ctx, "echo done; exit 100")
      env = [{"TECHAT_DATA", ctx.dir}, {"TECHAT_CTL_DEBUG", "1"}]
      sh = as_sh(ctx, unquote(shell))
      assert System.cmd(sh, [ctl, "owner"], env: env, stderr_to_stdout: true) == {"done\n", 0}
    end

    test "a stop as the command ends does not hide how it ended (#{shell} as sh)", ctx do
      # It ends once the signal has ended the script's wait, and before the
      # script looks whether it is still there.
      ctl =
        techatctl(ctx, """
        trap '' TERM; echo paused here
        while [ ! -e "$TECHAT_DATA/go" ]; do sleep 0.02; done; exit 100
        """)

      put_in_ctl(ctl, :after, "    status=$?", """
      [ -e "$TECHAT_DATA/go" ] || { touch "$TECHAT_DATA/go"; sleep 1; }
      """)

      port = open_ctl(ctx, ctl, as_sh(ctx, unquote(shell)))
      assert next_line(port) == "paused here"
      signal(port)
      assert_receive {^port, {:exit_status, 0}}, 10_000
      assert said(port) == ""
    end

    # The limit is on the script; root has none. bash 5 tries for 15 seconds.
    @no_more "ulimit -u 1 2>/dev/null || ulimit -p 1"
    test "no process can be started: said, and a stop still counts (#{shell} as sh)", ctx do
      sh = as_sh(ctx, unquote(shell))
      ctl = techatctl(ctx, "exit 100")
      put_in_ctl(ctl, :before, ~s("$here/techat" eval), @no_more)
      port = open_ctl(ctx, ctl, sh)
      assert_receive {^port, {:exit_status, 1}}, 40_000
      assert said(port) =~ "techatctl could not start the command."

      # The command takes the signal, or is ended by it.
      for takes <- ["trap 'exit 101' TERM;", ""] do
        loop = "for _ in #{String.duplicate("x ", 200)}; do sleep 0.05; done; exit 100"
        ctl = techatctl(ctx, "#{takes} echo paused here; #{loop}")
        put_in_ctl(ctl, :after, "child=$!", @no_more)
        port = open_ctl(ctx, ctl, sh)
        assert next_line(port) == "paused here"
        signal(port)
        assert_receive {^port, {:exit_status, status}}, 60_000
        assert {takes, status} == {takes, 143}
      end
    end

    # The rule at the top of the script. These end a shell, `set -e` or not.
    test "the script outlasts the command, whatever fails in it (#{shell} as sh)", ctx do
      ctl =
        techatctl(ctx, """
        trap 'touch "$TECHAT_DATA/ended"; exit 101' TERM
        touch "$TECHAT_DATA/ready"
        for _ in 1 2 3 4 5 6 7 8 9 10 $LONG; do sleep 0.05; done
        touch "$TECHAT_DATA/ended"; exit 3
        """)

      sh = as_sh(ctx, unquote(shell))
      {before, [started | rest]} = ctl |> File.read!() |> String.split("\n") |> split_at_start()
      assert length(rest) >= 4

      for fault <- [": >&77", ". /none", "x=$((1/0))"], at <- 0..(length(rest) - 1) do
        lines = before ++ [started | List.insert_at(rest, at, fault)]
        File.write!(ctl, Enum.join(lines, "\n"))

        for {long, status} <- [{"", 3}, {String.duplicate("x ", 600), 143}] do
          for name <- ["ready", "ended"], do: File.rm(Path.join(ctx.dir, name))
          env = [{~c"TECHAT_DATA", to_charlist(ctx.dir)}, {~c"LONG", to_charlist(long)}]
          opts = [:binary, :exit_status, :stderr_to_stdout, env: env, args: [ctl, "owner"]]
          port = open(sh, opts)

          if status == 143 do
            eventually(fn -> File.exists?(Path.join(ctx.dir, "ready")) end, 500, 10)
            signal(port)
          end

          assert_receive {^port, {:exit_status, got}}, 9_000, "#{fault} at #{at}"
          assert {fault, at, got} == {fault, at, status}
          assert File.exists?(Path.join(ctx.dir, "ended")), "left behind: #{fault} at #{at}"
        end
      end
    end
  end

  # Copies the script with `line` put in before or after each line that is `at`.
  defp put_in_ctl(ctl, where, at, line) do
    lines = ctl |> File.read!() |> String.split("\n")
    assert Enum.any?(lines, &String.starts_with?(&1, at))

    put =
      Enum.flat_map(lines, fn l ->
        case {String.starts_with?(l, at), where} do
          {true, :before} -> [line, l]
          {true, :after} -> [l, line]
          _ -> [l]
        end
      end)

    File.write!(ctl, Enum.join(put, "\n"))
    ctl
  end

  defp split_at_start(lines) do
    lines = Enum.reject(lines, &(&1 == ""))
    Enum.split(lines, Enum.find_index(lines, &(&1 == "child=$!")))
  end

  defp as_sh(ctx, shell) do
    sh = Path.join(ctx.root, "sh")
    File.rm(sh)
    File.ln_s!(shell, sh)
    sh
  end

  test "a program that ignores the signal is ended all the same", ctx do
    port = open_ctl(ctx, techatctl(ctx, "trap '' TERM; echo paused here; exec sleep 600"))
    assert next_line(port) == "paused here"
    signal(port)
    assert_receive {^port, {:exit_status, 143}}, 15_000
    said = said(port)
    assert said =~ "techatctl was stopped before it finished."
    assert said =~ "techatctl restore --undo"
  end

  test "however often it is told to stop, that takes no longer", ctx do
    port = open_ctl(ctx, techatctl(ctx, "trap '' TERM; echo paused here; exec sleep 600"))
    assert next_line(port) == "paused here"
    {:os_pid, pid} = Port.info(port, :os_pid)
    began = System.monotonic_time(:millisecond)

    # One a second, until it has ended.
    again = Task.async(fn -> keep_telling(pid) end)
    assert_receive {^port, {:exit_status, 143}}, 12_000
    assert (System.monotonic_time(:millisecond) - began) in 4_000..9_000
    assert Task.await(again) >= 4
  end

  defp keep_telling(pid, times \\ 0) do
    case System.cmd("kill", ["-TERM", to_string(pid)], stderr_to_stdout: true) do
      {_, 0} -> Process.sleep(1_000) && keep_telling(pid, times + 1)
      _ -> times
    end
  end

  # What it says has nowhere to go: a pipe that is full and that nobody reads.
  test "a command stops though nobody reads what it says", ctx do
    {ctl, code} = techatctl(ctx)

    File.write!(code, """
    Techat.Release.stoppable(fn ->
      File.write!(Path.join(System.fetch_env!("TECHAT_DATA"), "ready"), "")
      IO.read(:stdio, :line)
    end, ["restore"])
    """)

    out = python(ctx, "stuck_output.py", [Path.join(ctx.dir, "ready"), "/bin/sh", ctl, "restore"])
    assert out == "status 143\nleft 0\n"

    # Nor does the script itself, when it has the last word: it is told again
    # as it says it.
    ctl = techatctl(ctx, "touch \"$TECHAT_DATA/ready2\"; exec sleep 600")

    out =
      python(ctx, "stuck_output.py", [Path.join(ctx.dir, "ready2"), "/bin/sh", ctl, "restore"])

    assert out == "status 143\nleft 0\n"
  end

  defp open_ctl(ctx, ctl, sh \\ "/bin/sh") do
    open(sh, [
      :binary,
      :exit_status,
      :stderr_to_stdout,
      line: 1_000,
      env: [{~c"TECHAT_DATA", to_charlist(ctx.dir)}],
      args: [ctl, "restore", "any"]
    ])
  end

  defp signal(port) do
    {:os_pid, pid} = Port.info(port, :os_pid)
    {_, 0} = System.cmd("kill", ["-TERM", to_string(pid)])
  end

  # Stopped after the nth move.
  for signal <- ["TERM", "INT", "HUP", "QUIT"] do
    test "techatctl restore ended by #{signal} does not exit 0, and does when it is done", ctx do
      {ctl, code} = techatctl(ctx)

      start = fn n ->
        work = "Techat.Release.stoppable(fn -> {:ok, _} = #{restore(ctx)} end)"
        File.write!(code, code(n, work, ctx) <> "\nSystem.halt(100)")

        open("/bin/sh", [
          :binary,
          :exit_status,
          :stderr_to_stdout,
          line: 1_000,
          env: [{~c"TECHAT_DATA", to_charlist(ctx.dir)}],
          args: [ctl, "restore", "any"]
        ])
      end

      port = start.(4)
      assert "paused " <> _ = next_line(port)
      {:os_pid, pid} = Port.info(port, :os_pid)
      {_, 0} = System.cmd("kill", ["-#{unquote(signal)}", to_string(pid)])
      assert_receive {^port, {:exit_status, 143}}, 30_000
      assert said(port) =~ "Run `techatctl restore --undo`"
      assert {:ok, [_]} = Backup.undo(ctx.dir)

      port = start.(@moves + 1)
      assert next_line(port) == "finished"
      assert_receive {^port, {:exit_status, 0}}, 30_000
      assert holds(ctx.dir) == ["new"]
    end
  end

  test "a restore waits for no command and no command for it: each refuses the other", ctx do
    {:ok, command} = Techat.RestoreLock.share(ctx.dir)
    {:ok, another} = Techat.RestoreLock.share(ctx.dir)
    refute Techat.RestoreLock.running?(ctx.dir)
    assert {:error, reason} = Backup.restore(ctx.archive, ctx.dir, force: true)
    assert reason =~ "a techatctl command is using the database in #{ctx.dir}"
    # A server and a command do not mind each other.
    start_supervised!({Techat.ServingLock, dir: ctx.dir})
    stop_supervised!(Techat.ServingLock)
    for lock <- [command, another], do: Techat.FileLock.release(lock)

    {:ok, restoring} = Techat.RestoreLock.take(ctx.dir)
    assert {:error, "a restore is running" <> _} = Techat.RestoreLock.share(ctx.dir)
    Techat.FileLock.release(restoring)
    assert {:ok, _} = Backup.restore(ctx.archive, ctx.dir, force: true)
  end
end
