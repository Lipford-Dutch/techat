defmodule Techat.Uploads.ThumbnailsBusyTest do
  @moduledoc """
  A busy database delays a thumbnail and never loses it (#200): whatever
  the worker could not save or announce while another connection held
  SQLite's write lock, it saves and announces once the lock is free.
  """
  # In the sandbox every process shares one connection inside one
  # transaction, so nothing there is ever busy. Here the app's repo is
  # restarted on a database file of its own with the ordinary pool.
  use ExUnit.Case, async: false

  # For `Phoenix.LiveViewTest.live/2`.
  @endpoint TechatWeb.Endpoint

  import Ecto.Query, only: [from: 2]
  import Phoenix.ConnTest, only: [get: 2]
  import Phoenix.LiveViewTest, only: [live: 2, render: 1]
  import ExUnit.CaptureLog
  import Techat.{AccountsFixtures, ImageFixtures, UploadsFixtures}
  import TechatWeb.ConnCase, only: [eventually: 3]

  alias Ecto.Adapters.SQL.Sandbox
  alias Exqlite.Sqlite3
  alias Techat.Accounts.Scope
  alias Techat.{Chat, Repo}
  alias Techat.Uploads.{Storage, Thumbnailer, Thumbnails, Upload}

  setup_all do
    root = Path.join(System.tmp_dir!(), "techat-busy-test-#{System.unique_integer([:positive])}")
    data_dir = System.get_env("TECHAT_DATA")
    System.put_env("TECHAT_DATA", root)
    db = Techat.Data.database_path!()
    {:ok, _, _} = Techat.Backup.Database.migrate(db)

    :ok = Supervisor.terminate_child(Techat.Supervisor, Repo)

    on_exit(fn ->
      if data_dir,
        do: System.put_env("TECHAT_DATA", data_dir),
        else: System.delete_env("TECHAT_DATA")

      {:ok, _} = Supervisor.restart_child(Techat.Supervisor, Repo)
      Sandbox.mode(Repo, :manual)
      File.rm_rf!(root)
    end)

    # The queue's own defaults, but quicker to say no connection is free.
    start_supervised!(
      {Repo,
       database: db,
       pool: DBConnection.ConnectionPool,
       pool_size: 3,
       busy_timeout: 20,
       queue_target: 50,
       queue_interval: 100}
    )

    %{db: db}
  end

  # After `setup_all` above, so its worker stops before the repo does.
  use Techat.ThumbnailCase

  setup %{db: db} do
    Techat.DataCase.reset_limits_and_uploads()
    Repo.query!("DROP TRIGGER IF EXISTS refuse")
    Repo.query!("DROP TRIGGER IF EXISTS count_writes")
    Repo.query!("DROP TABLE IF EXISTS writes")
    Repo.delete_all(Upload)
    thumbnail_config(retry_ms: 20)
    member = member_fixture()
    {:ok, general} = Chat.get_room(Scope.for_member(member), "general")
    Chat.subscribe_room(Scope.for_member(member), general)
    test = self()
    id = "busy-#{System.unique_integer()}"

    # Every statement the worker runs, and how it went.
    :telemetry.attach(
      id,
      [:techat, :repo, :query],
      fn _, _, %{query: query, result: {status, _}}, _ ->
        if self() == Process.whereis(Thumbnailer), do: send(test, {:query, status, query})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)
    {:ok, lock} = Sqlite3.open(db)
    on_exit(fn -> Sqlite3.close(lock) end)
    %{member: member, scope: Scope.for_member(member), general: general, lock: lock}
  end

  defp post(ctx, contents) do
    files = for {bytes, i} <- Enum.with_index(contents), do: temp_file(bytes, "#{i}.png")
    {:ok, message} = Chat.create_message(ctx.scope, ctx.general, %{"body" => ""}, files)
    message
  end

  defp rows(message),
    do: Repo.all(from(u in Upload, where: u.message_id == ^message.id, order_by: u.id))

  # Runs `fun` with SQLite's write lock held by another connection until
  # the worker has been told that the database is busy, then `last`.
  defp while_locked(ctx, fun, last \\ fn -> :ok end) do
    capture_log(fn ->
      :ok = Sqlite3.execute(ctx.lock, "BEGIN IMMEDIATE")
      fun.()
      assert_receive {:query, :error, "UPDATE" <> _}
      last.()
      :ok = Sqlite3.execute(ctx.lock, "ROLLBACK")
    end)
  end

  # The message as an open page gets it once every file has an outcome.
  defp assert_announced(message, outcomes) do
    id = message.id

    receive do
      {:message_updated, %{id: ^id, uploads: uploads}} ->
        if outcomes(uploads) != outcomes, do: assert_announced(message, outcomes)
    after
      5_000 ->
        flunk(
          "not announced: #{inspect(outcomes)}; the rows say #{inspect(outcomes(rows(message)))}"
        )
    end
  end

  defp outcomes(uploads), do: Enum.map(uploads, &{&1.thumbnail_status, &1.thumbnail_reason})

  test "a thumbnail made while the database is busy is saved and announced later", ctx do
    :sys.suspend(Thumbnailer)
    message = post(ctx, [image(:png, 64, 32), image(:png, 64, 32)])
    while_locked(ctx, fn -> :sys.resume(Thumbnailer) end)

    assert_announced(message, [{"made", nil}, {"made", nil}])

    # No try left a file behind: two originals and two thumbnails.
    files = Path.wildcard(Path.join(Storage.root(), "??/??/*"))
    assert length(files) == 4
    for upload <- rows(message), do: assert(File.regular?(Techat.Uploads.thumbnail_path(upload)))
  end

  test "so is the reason there is none", ctx do
    :sys.suspend(Thumbnailer)
    message = post(ctx, [png(50_000, 50_000)])
    while_locked(ctx, fn -> :sys.resume(Thumbnailer) end)
    assert_announced(message, [{"none", "too_large"}])
  end

  test "images that found the queue full are not forgotten", ctx do
    serve()
    thumbnail_config(max_queue: 1)
    :sys.suspend(Thumbnailer)
    message = post(ctx, for(_ <- 1..3, do: image(:png, 64, 32)))
    while_locked(ctx, fn -> :sys.resume(Thumbnailer) end)
    assert_announced(message, List.duplicate({"made", nil}, 3))
  end

  test "a backfill waits for the database and counts the thumbnail as made", ctx do
    thumbnail_config(auto: false)
    message = post(ctx, [image(:png, 64, 32)])
    [upload] = rows(message)
    run = fn -> Task.async(fn -> Thumbnailer.run(upload.id) end) end
    while_locked(ctx, fn -> send(self(), {:run, run.()}) end)
    assert_received {:run, task}
    assert Task.await(task) == :made
  end

  test "a server's start marks what the last one left once the database is free", ctx do
    :sys.suspend(Thumbnailer)
    left = post(ctx, [image(:png, 64, 32)])
    while_locked(ctx, fn -> start_server() end)
    assert_announced(left, [{"none", "interrupted"}])

    # The worker alone restarted: what was queued is made.
    :sys.suspend(Thumbnailer)
    queued = post(ctx, [image(:png, 64, 32)])
    restart_worker()
    assert_announced(queued, [{"made", nil}])
  end

  test "an outcome saved by a worker killed before it announced it is announced by the next",
       ctx do
    serve()

    for {bytes, outcome} <- [
          {image(:png, 64, 32), {"made", nil}},
          {png(50_000, 50_000), {"none", "too_large"}}
        ] do
      worker = Process.whereis(Thumbnailer)
      :sys.get_state(worker)
      ref = Process.monitor(worker)
      stall_after_saving(worker)
      message = post(ctx, [bytes])
      assert_receive {:saved, ^worker}
      id = message.id
      refute_received {:message_updated, %{id: ^id}}

      # As its supervisor does when it does not stop in time.
      Process.exit(worker, :kill)
      assert_receive {:DOWN, ^ref, _, _, _}
      wait_for_worker(worker)
      assert_announced(message, [outcome])
    end
  end

  defp stall_after_saving(worker) do
    test = self()
    id = "stall-#{System.unique_integer()}"

    :telemetry.attach(
      id,
      [:techat, :repo, :query],
      fn _, _, %{query: query, result: {status, _}}, _ ->
        if self() == worker and status == :ok and query =~ ~r/^UPDATE "uploads"/ do
          send(test, {:saved, worker})
          Process.sleep(:infinity)
        end
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)
  end

  defp wait_for_worker(old) do
    case Process.whereis(Thumbnailer) do
      pid when is_pid(pid) and pid != old -> :sys.get_state(pid)
      _ -> Process.sleep(5) && wait_for_worker(old)
    end
  end

  # This VM is the server: its worker owns what waits.
  defp serve do
    start_server()
    :sys.get_state(Thumbnailer)
  end

  # Every `:message_updated` for the message so far, as outcomes.
  defp announced(message) do
    id = message.id

    receive do
      {:message_updated, %{id: ^id, uploads: uploads}} -> [outcomes(uploads) | announced(message)]
    after
      0 -> []
    end
  end

  # Waits until the worker has nothing left to do.
  defp idle(ms \\ 20_000) do
    case :sys.get_state(Thumbnailer) do
      %{running: nil, waiting: 0, unsettled: [], owed: [], retry: nil, rescan: nil} -> :ok
      state when ms <= 0 -> flunk("still busy: #{inspect(state)}")
      _ -> Process.sleep(10) && idle(ms - 10)
    end
  end

  test "a sweep during a long wait leaves nothing announced without its file", ctx do
    :sys.suspend(Thumbnailer)
    message = post(ctx, [image(:png, 64, 32)])
    [upload] = rows(message)

    while_locked(ctx, fn -> :sys.resume(Thumbnailer) end, fn -> :sys.suspend(Thumbnailer) end)

    # As after an hour's wait: every file is old enough to be swept.
    for path <- Path.wildcard(Path.join(Storage.root(), "??/??/*")),
        do: File.touch!(path, System.os_time(:second) - 7200)

    :ok = Techat.Uploads.sweep()
    assert [{"pending", nil}] = outcomes(rows(message))
    :sys.resume(Thumbnailer)
    assert_announced(message, [{"made", nil}])

    conn =
      Phoenix.ConnTest.build_conn()
      |> TechatWeb.ConnCase.sign_in_member(ctx.member)
      |> Phoenix.ConnTest.dispatch(TechatWeb.Endpoint, :get, "/uploads/#{upload.id}/thumbnail")

    assert conn.status == 200
    assert <<"RIFF", _::32, "WEBP", _::binary>> = conn.resp_body
  end

  test "a backfill in another VM leaves the server's overflow to it: one render, one announcement",
       ctx do
    serve()
    command = start_command()
    thumbnail_config(retry_ms: 3_000)
    renders = watch_renders()

    # Left `queue_full`, then taken back by a worker that finds the
    # database busy when it saves.
    :sys.suspend(Thumbnailer)
    message = post(ctx, [image(:png, 64, 32)])
    [%{id: id}] = rows(message)
    Repo.update_all(Upload, set: [thumbnail_status: "none", thumbnail_reason: "queue_full"])
    while_locked(ctx, fn -> restart_worker() end)

    assert {:ok, %{made: 0, failed: 0}} =
             :peer.call(command, Thumbnails, :backfill, [], 30_000)

    assert_announced(message, [{"made", nil}])
    idle()
    assert announced(message) == []
    assert renders.() == [id]
  end

  test "a backfill begun before the server leaves it what is posted since, and is outrun out loud",
       ctx do
    command = start_command()
    thumbnail_config(auto: false)
    offline = post(ctx, [image(:png, 64, 32), image(:png, 64, 32)])
    thumbnail_config(auto: true)
    [_, second] = rows(offline)
    Repo.update_all(Upload, set: [thumbnail_status: nil])
    {backfill, go_on} = paused_backfill(command)

    # The server starts, and is sent an image, while the command is paused
    # after its first.
    serve()
    :sys.suspend(Thumbnailer)
    fresh = post(ctx, [image(:png, 64, 32)])
    go_on.()
    assert {:ok, %{made: 2, skipped: 0, failed: 0}} = Task.await(backfill, 30_000)
    assert outcomes(rows(fresh)) == [{"pending", nil}]

    # An image the server had queued but the command made first is
    # announced here, once, without another render.
    renders = watch_renders()
    Thumbnailer.enqueue(second.id, ctx.member.id)
    :sys.resume(Thumbnailer)
    idle()
    assert announced(fresh) == [[{"made", nil}]]
    assert announced(offline) == [[{"made", nil}, {"made", nil}]]
    [%{id: fresh_id}] = rows(fresh)
    assert renders.() == [fresh_id]
  end

  test "an image that ends the command is named and tried last by the next runs (#229)", ctx do
    Process.flag(:trap_exit, true)
    thumbnail_config(auto: false)
    message = post(ctx, for(_ <- 1..5, do: image(:png, 64, 32)))
    ids = [_, bad, _, worse, _] = Enum.map(rows(message), & &1.id)
    Repo.update_all(Upload, set: [thumbnail_status: "none", thumbnail_reason: "interrupted"])
    made = fn -> for u <- rows(message), u.thumbnail_status == "made", do: u.id end

    # Stops at the first, as before.
    assert crashing_command([bad, worse]) == []
    assert made.() == Enum.take(ids, 1)

    # Past it, up to the other one.
    assert crashing_command([bad, worse]) == []
    assert made.() == Enum.take(ids, 3) -- [bad]

    # Everything else is made, then one of the two is tried, and next the other.
    assert crashing_command([bad, worse]) == [bad]
    assert made.() == ids -- [bad, worse]
    assert crashing_command([bad, worse]) == [worse]

    # One that was not to blame is made.
    assert crashing_command([bad]) == [bad]
    assert crashing_command([bad]) == [worse, bad]
    assert made.() == ids -- [bad]
    assert crashing_command([]) == [bad]
    assert made.() == ids
    refute File.exists?(Path.join(Techat.Data.dir!(), "thumbnails-tried"))
  end

  # A backfill in a VM of its own that ends when it renders one of `ids`, as when
  # the decoder crashes. Returns the ids it said it tries again.
  defp crashing_command(ids) do
    command = start_command()
    said = Path.join(Techat.Data.dir!(), "said")
    File.write!(said, "")
    on_exit(fn -> File.rm(said) end)

    code = """
    crash = fn _, _, %{upload_id: id}, _ -> if id in ids, do: :erlang.halt(139, flush: false) end
    :telemetry.attach("crash", [:techat, :thumbnail, :render], crash, nil)
    retrying = fn upload -> File.write!(said, "\#{upload.id}\n", [:append]) end
    Techat.Uploads.Thumbnails.backfill(fn _ -> :ok end, retrying)
    """

    try do
      :peer.call(command, Code, :eval_string, [code, [ids: ids, said: said]], 60_000)
      :peer.stop(command)
    catch
      :exit, _ -> :ended
    end

    for line <- File.read!(said) |> String.split(), do: String.to_integer(line)
  end

  # The backfill in the other VM, held as it renders its first image.
  defp held_backfill(command) do
    paused_command(command, """
    handler = fn _, _, _, _ -> pause.() end
    :telemetry.attach("hold", [:techat, :thumbnail, :render], handler, nil)
    Techat.Uploads.Thumbnails.backfill()
    """)
  end

  # The backfill in the other VM, paused after its first image, and the
  # function that lets it go on. A file says so: that VM can call nothing
  # here, and has none of this test's code.
  defp paused_backfill(command),
    do: paused_command(command, "Techat.Uploads.Thumbnails.backfill(fn _ -> pause.() end)")

  defp paused_command(command, code) do
    dir = Techat.Data.dir!()
    [paused, go] = for name <- ["paused", "go"], do: Path.join(dir, name)
    on_exit(fn -> Enum.each([paused, go], &File.rm/1) end)

    code = """
    wait = fn wait -> File.exists?(go) || (Process.sleep(10) && wait.(wait)) end

    pause = fn ->
      File.write!(paused, "")
      wait.(wait)
    end

    #{code}
    """

    task =
      Task.async(fn ->
        {result, _} =
          :peer.call(command, Code, :eval_string, [code, [paused: paused, go: go]], 60_000)

        result
      end)

    assert eventually(fn -> File.exists?(paused) end, 30_000, 10)
    {task, fn -> File.write!(go, "") end}
  end

  # Collects the ids the worker renders; the function returned gives them.
  defp watch_renders do
    test = self()
    id = "renders-#{System.unique_integer()}"

    :telemetry.attach(
      id,
      [:techat, :thumbnail, :render],
      fn _, _, %{upload_id: upload_id}, _ -> send(test, {:render, upload_id}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)
    &rendered/0
  end

  defp rendered do
    receive do
      {:render, id} -> [id | rendered()]
    after
      0 -> []
    end
  end

  # A second VM on the same data folder, as `techatctl` is.
  defp start_command, do: start_other(tool: true, serve: false)

  # Another VM: a command, or a whole server on a port of its own.
  # `before` is code that VM runs before the app starts.
  defp start_other([tool: tool?, serve: serve?], before \\ "") do
    paths = Enum.flat_map(:code.get_path(), &[~c"-pa", &1])
    {:ok, peer, _} = :peer.start_link(%{connection: :standard_io, args: paths})

    env =
      for {app, _, _} <- Application.loaded_applications(),
          do: {app, Application.get_all_env(app)}

    env =
      update_in(env, [Access.filter(&(elem(&1, 0) == :techat)), Access.elem(1)], fn env ->
        repo =
          Keyword.merge(env[Repo], pool: DBConnection.ConnectionPool, pool_size: 2, database: nil)

        endpoint =
          Keyword.merge(env[TechatWeb.Endpoint],
            server: serve?,
            http: [ip: {127, 0, 0, 1}, port: 0]
          )

        Keyword.merge(env, [
          {:tool, tool?},
          {TechatWeb.Endpoint, endpoint},
          {Repo, Keyword.delete(repo, :database)}
        ])
      end)

    for {app, _} <- env, do: :peer.call(peer, :application, :load, [app])
    :ok = :peer.call(peer, :application, :set_env, [env])
    {:ok, _} = :peer.call(peer, :application, :ensure_all_started, [:telemetry])
    :peer.call(peer, Code, :eval_string, [before])
    {:ok, _} = :peer.call(peer, :application, :ensure_all_started, [:techat], 30_000)
    peer
  end

  for {name, limits, count} <- [
        {"a queue of one", [max_queue: 1], 4},
        {"the default queue", [], 30}
      ] do
    test "images posted before the worker could look at what the last server left are not part of it (#{name})",
         ctx do
      posted_before_recovery(ctx, unquote(limits), unquote(count))
    end
  end

  defp posted_before_recovery(ctx, limits, count) do
    thumbnail_config([retry_ms: 1_000] ++ limits)
    :sys.suspend(Thumbnailer)
    left = post(ctx, [image(:png, 64, 32)])

    capture_log(fn ->
      start_server(fn -> send(self(), {:holders, take_pool()}) end)
      assert %{retry: timer} = :sys.get_state(Thumbnailer, 30_000)
      assert timer
    end)

    assert_received {:holders, holders}
    for pid <- holders, do: send(pid, :release)
    for _ <- holders, do: assert_receive(:released)

    messages = for _ <- 1..count, do: post(ctx, [image(:png, 64, 32)])
    idle()
    assert outcomes(rows(left)) == [{"none", "interrupted"}]
    for message <- messages, do: assert(outcomes(rows(message)) == [{"made", nil}])
  end

  # Every connection of the pool is taken until these processes are told to
  # release them.
  defp take_pool(connections \\ 3) do
    test = self()

    for _ <- 1..connections do
      pid =
        spawn_link(fn ->
          Repo.checkout(fn ->
            send(test, :holding)
            receive do: (:release -> :ok)
          end)

          send(test, :released)
        end)

      assert_receive :holding
      pid
    end
  end

  test "a row an error left without an outcome is made at the next look, with no restart", ctx do
    thumbnail_config(rescan_ms: 400)
    serve()
    :sys.suspend(Thumbnailer)
    message = post(ctx, [image(:png, 64, 32)])
    [upload] = rows(message)
    refuse_updates(upload)

    capture_log(fn ->
      :sys.resume(Thumbnailer)
      assert_receive {:query, :error, "UPDATE" <> _}
      idle()
    end)

    assert outcomes(rows(message)) == [{"pending", nil}]
    Repo.query!("DROP TRIGGER refuse")
    assert_announced(message, [{"made", nil}])
    # Later looks find nothing to do.
    renders = watch_renders()
    Process.sleep(1_000)
    assert renders.() == []
    assert announced(message) == []
  end

  test "what the last server left is not made when an error stops it being marked", ctx do
    thumbnail_config(rescan_ms: 400)
    :sys.suspend(Thumbnailer)
    left = post(ctx, [image(:png, 64, 32)])
    [upload] = rows(left)
    refuse_updates(upload)
    renders = watch_renders()

    capture_log(fn ->
      start_server()
      assert_receive {:query, :error, "UPDATE" <> _}
      # Again at the next look, and a new image is made meanwhile.
      fresh = post(ctx, [image(:png, 64, 32)])
      assert_announced(fresh, [{"made", nil}])
      [%{id: fresh_id}] = rows(fresh)
      assert_receive {:query, :error, "UPDATE" <> _}
      assert renders.() == [fresh_id]
    end)

    Repo.query!("DROP TRIGGER refuse")
    assert_announced(left, [{"none", "interrupted"}])
    assert renders.() == []
  end

  # An error that is not a busy database, for one row.
  defp refuse_updates(upload) do
    Repo.query!("""
    CREATE TRIGGER refuse BEFORE UPDATE ON uploads WHEN old.id = #{upload.id}
    BEGIN SELECT RAISE(ABORT, 'database or disk is full'); END
    """)
  end

  test "with the database busy the queue stays capped, and an image past it costs one id in memory",
       ctx do
    thumbnail_config(max_queue: 5, max_queue_per_member: 3, retry_ms: 1_000)
    serve()
    :sys.suspend(Thumbnailer)
    messages = for _ <- 1..12, do: post(ctx, for(_ <- 1..5, do: image(:png, 16, 8)))
    ids = for message <- messages, %{id: id} <- rows(message), do: id

    while_locked(ctx, fn ->
      :sys.resume(Thumbnailer)
      # Answered once it has read all 60 messages.
      state = :sys.get_state(Thumbnailer)
      assert state.waiting == 3
      # One being made or just made, and the first to find the queue full.
      held = length(state.unsettled) + if(state.running, do: 1, else: 0)
      assert held == 2
      # All others, one id each: this grows with what is posted, with no cap.
      assert length(state.owed) == 60 - 3 - 2
      assert state.owed -- ids == []
    end)

    idle()

    for message <- messages,
        do: assert(outcomes(rows(message)) == List.duplicate({"made", nil}, 5))

    assert %{owed: []} = :sys.get_state(Thumbnailer)
  end

  test "a worker catching up with many images makes others and answers in between (#212)", ctx do
    thumbnail_config(max_queue: 5, max_queue_per_member: 3, retry_ms: 60_000)
    serve()
    :sys.suspend(Thumbnailer)
    messages = for _ <- 1..12, do: post(ctx, for(_ <- 1..5, do: image(:png, 16, 8)))
    while_locked(ctx, fn -> :sys.resume(Thumbnailer) end, fn -> :sys.get_state(Thumbnailer) end)

    owed = length(:sys.get_state(Thumbnailer).owed)
    release_jobs = hold_jobs()
    worker = Process.whereis(Thumbnailer)
    :erlang.suspend_process(worker)
    # The database is free. Asked twice, it still catches up only once.
    send(Thumbnailer, :retry)
    send(Thumbnailer, :look_again)
    # Asks after each of the two.
    asked = Task.async(fn -> :sys.get_state(Thumbnailer) end)
    assert eventually(fn -> mailbox(worker) == 3 end, 1_000, 5)
    :erlang.resume_process(worker)

    state = Task.await(asked)
    assert length(state.owed) == owed - 1
    assert state.running != nil
    assert_receive {:held, job, _id}
    release_jobs.()
    Process.exit(job, :kill)

    idle()
    outcomes = for message <- messages, outcome <- outcomes(rows(message)), do: outcome
    assert Enum.frequencies(outcomes) == %{{"made", nil} => 59, {"none", "crashed"} => 1}
  end

  defp mailbox(pid), do: pid |> Process.info(:message_queue_len) |> elem(1)

  test "more images than one batch reads are all made (#208)", ctx do
    thumbnail_config(max_queue: 1)
    :sys.suspend(Thumbnailer)
    message = post(ctx, for(_ <- 1..6, do: image(:png, 16, 8)))
    :sys.resume(Thumbnailer)
    idle()
    assert outcomes(rows(message)) == List.duplicate({"made", nil}, 6)
  end

  # The library gives these no field that tells the second from a lost
  # connection, so it is known by its text. Made by the library itself, so
  # an update that words them otherwise fails here.
  test "the pool's own two errors for no free connection count as busy" do
    # The time is up when the pool hands the connection over.
    late = catch_error(Repo.query!("SELECT 1", [], timeout: 0))
    assert %DBConnection.ConnectionError{reason: :error} = late
    assert Thumbnails.busy?(late)

    holders = take_pool()
    dropped = catch_error(Repo.query!("SELECT 1"))
    for pid <- holders, do: send(pid, :release)
    for _ <- holders, do: assert_receive(:released)
    assert %DBConnection.ConnectionError{reason: :queue_timeout} = dropped
    assert Thumbnails.busy?(dropped)
  end

  test "only an error that can clear counts as busy" do
    queued = DBConnection.ConnectionError.exception("dropped from queue", :queue_timeout)
    lost = DBConnection.ConnectionError.exception("connection is closed", :error)

    assert Thumbnails.busy?(%Exqlite.Error{message: "Database busy"})
    assert Thumbnails.busy?(queued)
    # As a preload's task exits with it.
    assert Thumbnails.busy?({{queued, []}, {Task.Supervised, :stream, [5_000]}})
    late = "connection not available because deadline reached while in queue"
    assert Thumbnails.busy?(DBConnection.ConnectionError.exception(late))
    refute Thumbnails.busy?(lost)
    refute Thumbnails.busy?(%Exqlite.Error{message: "database or disk is full"})
    refute Thumbnails.busy?({:noproc, {GenServer, :call, []}})
  end

  test "it waits longer after each try", ctx do
    thumbnail_config(retry_ms: 40, max_retry_ms: 150)
    :sys.suspend(Thumbnailer)
    message = post(ctx, [image(:png, 64, 32)])

    while_locked(ctx, fn -> :sys.resume(Thumbnailer) end, fn ->
      gaps =
        for _ <- 1..4 do
          since = System.monotonic_time(:millisecond)
          assert_receive {:query, :error, "UPDATE" <> _}
          System.monotonic_time(:millisecond) - since
        end

      # 40, 80, then never more than 150 to wait; a slow machine adds to each.
      for {gap, least} <- Enum.zip(gaps, [30, 70, 140, 140]), do: assert(gap >= least)
      assert %{delay: 150} = :sys.get_state(Thumbnailer)
    end)

    assert_announced(message, [{"made", nil}])
    # Back to the first wait once it has saved.
    assert %{delay: nil, retry: nil} = :sys.get_state(Thumbnailer)
  end

  test "an error that is not a busy database is not tried again and holds up nothing", ctx do
    serve()
    :sys.suspend(Thumbnailer)
    message = post(ctx, [image(:png, 64, 32), image(:png, 64, 32)])
    [first, _] = rows(message)

    refuse_updates(first)

    log =
      capture_log(fn ->
        :sys.resume(Thumbnailer)
        assert_announced(message, [{"pending", nil}, {"made", nil}])
        idle()
      end)

    Repo.query!("DROP TRIGGER refuse")
    assert log =~ "database or disk is full"
    # Asked once, and once more by the batch that reads what is left.
    assert length(Regex.scan(~r/disk is full/, log)) <= 2
  end

  test "an image already announced is not announced again after a crash", ctx do
    serve()
    thumbnail_config(max_queue: 1, retry_ms: 1_000)
    :sys.suspend(Thumbnailer)
    a = post(ctx, [image(:png, 64, 32)])
    worker = Process.whereis(Thumbnailer)
    ref = Process.monitor(worker)

    # B waits in the queue and C finds it full, while A cannot be saved.
    while_locked(ctx, fn -> :sys.resume(Thumbnailer) end, fn -> :sys.suspend(Thumbnailer) end)
    b = post(ctx, [image(:png, 64, 32)])
    c = post(ctx, [image(:png, 64, 32)])

    # The next row saved after A's is where the worker stalls and dies.
    [%{id: a_id}] = rows(a)
    test = self()
    stall = "stall-#{System.unique_integer()}"

    :telemetry.attach(
      stall,
      [:techat, :repo, :query],
      fn _, _, %{query: query, params: params}, _ ->
        if self() == worker and query =~ ~r/^UPDATE "uploads"/ and a_id not in params do
          send(test, :stalled)
          Process.sleep(:infinity)
        end
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(stall) end)
    :sys.resume(Thumbnailer)
    assert_receive :stalled
    assert announced(a) == [[{"made", nil}]]
    Process.exit(worker, :kill)
    assert_receive {:DOWN, ^ref, _, _, _}
    wait_for_worker(worker)
    idle()
    assert announced(a) == []

    for message <- [b, c], do: assert([{"made", nil}] = outcomes(rows(message)))
  end

  # The list under "A server's start" in `Techat.Uploads.Thumbnailer`.
  describe "a server's start" do
    test "1. the line is drawn before the worker: what is posted after it is made", ctx do
      left = left_by_last_server(ctx)
      test = self()
      start_server(fn -> send(test, {:fresh, post(ctx, [image(:png, 64, 32)])}) end)
      assert_received {:fresh, fresh}
      idle()
      assert outcomes(rows(left)) == [{"none", "interrupted"}]
      assert outcomes(rows(fresh)) == [{"made", nil}]
    end

    test "1. a server that cannot draw it asks again, then does not start and says why", ctx do
      thumbnail_config(start_retry_ms: 10)
      left = left_by_last_server(ctx)
      asked = count_failed_asks()
      holders = take_pool()

      log =
        capture_log(fn ->
          assert {:error, sentence} = Thumbnailer.server_starting()
          assert sentence =~ "could not read the newest upload's id from its database"
          assert sentence =~ "the database stayed busy"
          assert sentence =~ "It is safe to start techat again."
          send(self(), {:sentence, sentence})
        end)

      assert_received {:sentence, sentence}
      assert log =~ sentence
      assert asked.() == 5
      for pid <- holders, do: send(pid, :release)
      for _ <- holders, do: assert_receive(:released)
      assert outcomes(rows(left)) == [{"pending", nil}]
    end

    test "1. a database busy for a moment does not stop the start", ctx do
      thumbnail_config(start_retry_ms: 200)
      left = left_by_last_server(ctx)
      count_failed_asks()
      holders = take_pool()
      # They let go once it has been told so the first time.
      test = self()

      spawn_link(fn ->
        send(test, {:releaser, self()})
        receive do: (:failed_ask -> for(pid <- holders, do: send(pid, :release)))
      end)

      assert_receive {:releaser, releaser}
      Process.put(:tell, releaser)
      start_server()
      for _ <- holders, do: assert_receive(:released)
      idle()
      assert outcomes(rows(left)) == [{"none", "interrupted"}]
    end

    test "1. the application draws it once, before the worker and the endpoint", ctx do
      left = left_by_last_server(ctx)
      server = start_other(tool: false, serve: true)
      children = :peer.call(server, Supervisor, :which_children, [Techat.Supervisor])
      # Newest first; a one-shot that has run is gone from the list.
      ids = children |> Enum.map(&elem(&1, 0)) |> Enum.reverse()
      at = fn id -> Enum.find_index(ids, &(&1 == id)) end
      assert at.(Thumbnailer) < at.(TechatWeb.Endpoint)

      assert eventually(
               fn -> outcomes(rows(left)) == [{"none", "interrupted"}] end,
               10_000,
               20
             )

      path = temp_file(image(:png, 64, 32), "new.png")
      args = [ctx.scope, ctx.general, %{"body" => ""}, [path]]
      {:ok, fresh} = :peer.call(server, Chat, :create_message, args)
      assert eventually(fn -> outcomes(rows(fresh)) == [{"made", nil}] end, 10_000, 20)
      assert outcomes(rows(left)) == [{"none", "interrupted"}]

      # The folder is free for the next test once that VM has ended.
      :peer.stop(server)
      dir = Techat.Data.dir!()
      assert eventually(fn -> not Techat.ServingLock.held?(dir) end, 10_000, 20)
    end

    test "2. an image posted while the worker waits for a connection is made", ctx do
      left = left_by_last_server(ctx)
      holders = take_pool(2)

      # The last connection is this test's, which posts through it.
      posted =
        Repo.checkout(fn ->
          capture_log(fn ->
            start_server()
            assert %{retry: timer} = :sys.get_state(Thumbnailer, 30_000)
            assert timer
          end)

          post_while_asking(ctx, Process.whereis(Thumbnailer), 20)
        end)

      for pid <- holders, do: send(pid, :release)
      for _ <- holders, do: assert_receive(:released)
      idle()
      assert outcomes(rows(left)) == [{"none", "interrupted"}]

      for message <- posted do
        assert outcomes(rows(message)) == [{"made", nil}]
        assert announced(message) == [[{"made", nil}]]
      end
    end

    # However many queries the worker makes before it is idle, it is paused
    # after each in turn, and an image is posted there. Its message to the
    # worker then waits in the mailbox.
    for ending <- [:goes_on, :is_killed] do
      test "2, 3, 4. an image posted at any step of it is made, once (the worker #{ending})",
           ctx do
        steps = every_step(ctx, unquote(ending), watch_renders(), 1)
        # At least: mark, announce, read a batch.
        assert steps >= 3
      end
    end

    test "3. until what was left is marked, no batch reads it, and a new worker marks it", ctx do
      left = left_by_last_server(ctx)
      [upload] = rows(left)
      refuse_updates(upload)
      renders = watch_renders()

      capture_log(fn ->
        start_server()
        fresh = post(ctx, [image(:png, 64, 32)])
        assert_announced(fresh, [{"made", nil}])
        send(Thumbnailer, :look_again)
        idle()
        [%{id: fresh_id}] = rows(fresh)
        assert renders.() == [fresh_id]
        assert outcomes(rows(left)) == [{"pending", nil}]
      end)

      Repo.query!("DROP TRIGGER refuse")
      # Posted before the second worker, which still has to mark.
      :sys.suspend(Thumbnailer)
      later = post(ctx, [image(:png, 64, 32)])
      restart_worker()
      idle()
      assert outcomes(rows(left)) == [{"none", "interrupted"}]
      assert outcomes(rows(later)) == [{"made", nil}]
    end

    for {name, refused} <- [
          {"its marking", "NEW.thumbnail_reason = 'interrupted'"},
          {"every update", "1"}
        ] do
      test "4. the image a worker died making is not made again while #{name} is refused", ctx do
        serve()
        renders = watch_renders()
        release_jobs = hold_jobs()
        died = post(ctx, [image(:png, 64, 32)])
        assert_receive {:held, _job, id}

        Repo.query!("""
        CREATE TRIGGER refuse BEFORE UPDATE ON uploads WHEN old.id = #{id} AND #{unquote(refused)}
        BEGIN SELECT RAISE(ABORT, 'database or disk is full'); END
        """)

        release_jobs.()

        log =
          capture_log(fn ->
            kill_worker()
            # Nor at a look, by its own late message, or by a third worker.
            look()
            look()
            Thumbnailer.enqueue(id, ctx.member.id)
            idle()
            kill_worker()
            look()
          end)

        assert log =~ "disk is full"
        assert outcomes(rows(died)) == [{"pending", nil}]
        # Others are made meanwhile.
        other = post(ctx, [image(:png, 64, 32)])
        idle()
        assert outcomes(rows(other)) == [{"made", nil}]

        Repo.query!("DROP TRIGGER refuse")
        look()
        assert outcomes(rows(died)) == [{"none", "interrupted"}]
        assert announced(died) == [[{"none", "interrupted"}]]
        assert Enum.count(renders.(), &(&1 == id)) <= 1
      end
    end

    # Were it written down only after the job starts, a worker killed in
    # between would leave no trace of the image. The job looks as it starts.
    test "4. an image is written down before the job that makes it starts", ctx do
      serve()
      facts = :persistent_term.get({Thumbnailer, :server})
      test = self()
      id = "written-down-#{System.unique_integer()}"

      :telemetry.attach(
        id,
        [:techat, :thumbnail, :render],
        fn _, _, %{upload_id: id}, _ ->
          send(test, {:written_down, id, :atomics.get(facts, 2)})
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(id) end)
      for _ <- 1..5, do: post(ctx, for(_ <- 1..10, do: image(:png, 16, 8)))
      idle()

      # Often enough that a job overtakes the worker at least once.
      for _ <- 1..9 do
        Repo.update_all(Upload, set: [thumbnail_status: "none", thumbnail_reason: "queue_full"])
        look()
      end

      for _ <- 1..500 do
        assert_received {:written_down, id, in_flight}
        assert in_flight == id
      end
    end

    # The whole VM ends as the image reaches libvips, as in a decoder's crash.
    test "4. an image that brings the server down does so once, though it had found the queue full",
         ctx do
      [bad, good] = messages = for _ <- 1..2, do: left_by_last_server(ctx)
      full = [thumbnail_status: "none", thumbnail_reason: "queue_full"]
      Repo.update_all(Upload, set: full)
      [%{id: bad_id}] = rows(bad)

      dies = """
      :telemetry.attach("dies", [:techat, :thumbnail, :render], fn _, _, %{upload_id: id}, _ ->
        if id == #{bad_id}, do: :erlang.halt(9, flush: false)
      end, nil)
      """

      Process.flag(:trap_exit, true)

      # Its start, or what is asked of it, ends with it.
      capture_log(fn ->
        try do
          server = start_other([tool: false, serve: true], dies)
          ref = Process.monitor(server)
          assert_receive {:DOWN, ^ref, _, _, _}, 10_000
        catch
          :exit, _ -> :died
          :error, {:badmatch, _} -> :died
        end
      end)

      dir = Techat.Data.dir!()
      assert eventually(fn -> not Techat.ServingLock.held?(dir) end, 10_000, 20)
      # It did reach the image, and only that one.
      assert outcomes(rows(good)) == [{"none", "queue_full"}]

      server = start_other([tool: false, serve: true], dies)

      assert eventually(
               fn ->
                 Enum.map(messages, &outcomes(rows(&1))) ==
                   [[{"none", "interrupted"}], [{"made", nil}]]
               end,
               10_000,
               20
             )

      :peer.stop(server)
      assert eventually(fn -> not Techat.ServingLock.held?(dir) end, 10_000, 20)
    end

    test "4. an image is not made while the database cannot say that it is", ctx do
      thumbnail_config(auto: false)
      [upload] = rows(message = post(ctx, [image(:png, 64, 32)]))
      full = [thumbnail_status: "none", thumbnail_reason: "queue_full"]
      Repo.update_all(Upload, set: full)
      thumbnail_config(auto: true)
      refuse_updates(upload)
      renders = watch_renders()

      log =
        capture_log(fn ->
          serve()
          look()
        end)

      assert log =~ "disk is full"
      assert renders.() == []
      assert outcomes(rows(message)) == [{"none", "queue_full"}]
      Repo.query!("DROP TRIGGER refuse")
      look()
      assert renders.() == [upload.id]
      assert outcomes(rows(message)) == [{"made", nil}]
    end

    test "4. nor once it is marked, by a message that comes late: only by the backfill", ctx do
      serve()
      renders = watch_renders()
      release_jobs = hold_jobs()
      died = post(ctx, [image(:png, 64, 32)])
      assert_receive {:held, _job, id}
      release_jobs.()
      renders.()
      kill_worker()
      assert announced(died) == [[{"none", "interrupted"}]]

      Thumbnailer.enqueue(id, ctx.member.id)
      idle()
      assert renders.() == []
      assert outcomes(rows(died)) == [{"none", "interrupted"}]
      assert announced(died) == [[{"none", "interrupted"}]]

      assert Thumbnailer.run(id) == :made
      assert renders.() == [id]
    end

    test "4. a new lock on the folder is not a new server: nothing posted is marked", ctx do
      serve()
      :sys.suspend(Thumbnailer)
      message = post(ctx, [image(:png, 64, 32)])
      stop_supervised!(Techat.ServingLock)
      start_supervised!({Techat.ServingLock, name: Techat.ServingLock})
      restart_worker()
      idle()
      assert outcomes(rows(message)) == [{"made", nil}]
    end

    test "9. what was left is announced though the worker dies as it has marked it", ctx do
      left = left_by_last_server(ctx)

      # An open room was told `pending`, and the first try finds the database busy.
      while_locked(ctx, fn -> start_server() end, fn ->
        stall_after_saving(Process.whereis(Thumbnailer))
      end)

      worker = Process.whereis(Thumbnailer)
      assert_receive {:saved, ^worker}, 5_000
      assert outcomes(rows(left)) == [{"none", "interrupted"}]
      assert announced(left) == []
      kill_worker()
      assert announced(left) == [[{"none", "interrupted"}]]
    end

    test "9. an outcome whose announcement failed is announced at the next look", ctx do
      serve()
      :sys.suspend(Thumbnailer)
      message = post(ctx, [image(:png, 64, 32)])
      Repo.query!("ALTER TABLE messages RENAME TO messages_away")

      log =
        capture_log(fn ->
          :sys.resume(Thumbnailer)
          idle()
        end)

      Repo.query!("ALTER TABLE messages_away RENAME TO messages")
      assert log =~ "no such table"
      assert outcomes(rows(message)) == [{"made", nil}]
      assert announced(message) == []
      look()
      assert announced(message) == [[{"made", nil}]]
    end

    test "5. an image a backfill had taken before the start is saved once and announced once",
         ctx do
      command = start_command()
      message = left_by_last_server(ctx)
      [%{id: id}] = rows(message)
      Repo.update_all(Upload, set: [thumbnail_status: "none", thumbnail_reason: "queue_full"])
      {backfill, go_on} = held_backfill(command)

      serve()
      idle()
      assert [%{thumbnail_name: name}] = rows(message)
      assert name
      go_on.()
      assert {:ok, %{made: 0, skipped: 1, failed: 0}} = Task.await(backfill, 30_000)
      idle()

      assert [%{id: ^id, thumbnail_status: "made", thumbnail_name: ^name}] = rows(message)
      assert announced(message) == [[{"made", nil}]]
      # The original and one thumbnail: the other was thrown away.
      assert length(Path.wildcard(Path.join(Storage.root(), "??/??/*"))) == 2
    end

    test "5. a worker in a VM that is no server leaves both kinds alone", ctx do
      thumbnail_config(rescan_ms: 10)
      left = left_by_last_server(ctx)
      full = left_by_last_server(ctx)
      [%{id: id}] = rows(full)

      Repo.update_all(from(u in Upload, where: u.id == ^id),
        set: [thumbnail_status: "none", thumbnail_reason: "queue_full"]
      )

      restart_worker()
      given = post(ctx, [image(:png, 64, 32)])
      assert_announced(given, [{"made", nil}])
      Process.sleep(100)
      idle()
      assert outcomes(rows(left)) == [{"pending", nil}]
      assert outcomes(rows(full)) == [{"none", "queue_full"}]
    end
  end

  # Posts an image while the worker is waiting for a connection, so that its
  # message stays in the mailbox. On a slow machine the worker may have
  # given up meanwhile: then once more. Returns every message posted.
  defp post_while_asking(ctx, worker, tries) do
    waiting = {:current_function, {DBConnection.Holder, :checkout_call, 5}}
    assert eventually(fn -> Process.info(worker, :current_function) == waiting end, 5_000, 1)
    message = post(ctx, [image(:png, 64, 32)])
    [%{id: id, thumbnail_status: "pending"}] = rows(message)
    {:messages, mailbox} = Process.info(worker, :messages)

    cond do
      Enum.any?(mailbox, &match?({:"$gen_cast", {:enqueue, ^id, _}}, &1)) -> [message]
      tries > 1 -> [message | post_while_asking(ctx, worker, tries - 1)]
      true -> flunk("the worker never waited long enough")
    end
  end

  # The table under "What may replace what" in `Techat.Uploads.Thumbnailer`.
  test "each update replaces only the outcomes it may", ctx do
    thumbnail_config(auto: false)
    [%{id: id}] = rows(post(ctx, [image(:png, 64, 32)]))
    thumb = %{data: "webp", width: 1, height: 1, animated: false}
    states = [nil, "pending", "queue_full", "interrupted", "timeout", "made"]

    # Counts the writes: one may leave the same outcome as before.
    Repo.query!("CREATE TABLE writes (upload_id INTEGER)")

    Repo.query!("""
    CREATE TRIGGER count_writes AFTER UPDATE ON uploads
    BEGIN INSERT INTO writes VALUES (new.id); END
    """)

    updates = [
      {fn -> Thumbnails.mark_being_made(id) end, ["queue_full"]},
      {fn -> Thumbnails.mark_none(id, :queue_full, false) end, ["pending"]},
      {fn -> Thumbnails.mark_none(id, :queue_full, true) end, ["pending"]},
      {fn -> Thumbnails.mark_interrupted(id) end, ["pending"]},
      {fn -> Thumbnails.mark_none(id, :interrupted, false) end, [nil, "pending", "queue_full"]},
      {fn -> Thumbnails.mark_none(id, :crashed, false) end, [nil, "pending", "queue_full"]},
      {fn -> Thumbnails.record(id, thumb, false) end, [nil, "pending", "queue_full"]},
      {fn -> Thumbnails.mark_none(id, :crashed, true) end,
       List.delete(states, "timeout") -- ["made"]},
      {fn -> Thumbnails.record(id, thumb, true) end, List.delete(states, "timeout") -- ["made"]}
    ]

    for {{update, may}, n} <- Enum.with_index(updates), state <- states do
      {status, reason} =
        if state in [nil, "pending", "made"], do: {state, nil}, else: {"none", state}

      set = [thumbnail_status: status, thumbnail_reason: reason, thumbnail_name: "before"]
      Repo.update_all(from(u in Upload, where: u.id == ^id), set: set)
      Repo.query!("DELETE FROM writes")
      update.()
      %{rows: [[writes]]} = Repo.query!("SELECT count(*) FROM writes")
      assert {n, state, writes} == {n, state, if(state in may, do: 1, else: 0)}
    end

    Repo.query!("DROP TRIGGER count_writes")
    Repo.query!("DROP TABLE writes")
  end

  describe "the periodic look" do
    test "6. leaves a start that waits for the database to its retry", ctx do
      thumbnail_config(rescan_ms: 50, retry_ms: 1_000)
      left = left_by_last_server(ctx)
      log = while_locked(ctx, fn -> start_server() end, fn -> looks_during_retry() end)
      assert log =~ "Database busy"
      assert_announced(left, [{"none", "interrupted"}])
    end

    test "6. does not start a pass under way again: a row that always fails holds up no other",
         ctx do
      # One at a time, so the second is read after the first.
      thumbnail_config(max_queue: 2, max_queue_per_member: 1)
      test = self()

      start_server(fn ->
        message = post(ctx, [image(:png, 64, 32), image(:png, 64, 32)])
        refuse_updates(hd(rows(message)))
        look_at_each_render()
        send(test, {:posted, message})
      end)

      assert_received {:posted, message}
      [%{id: failing}, %{id: healthy}] = rows(message)

      capture_log(fn ->
        # The first pass, then the next, which has only one left to try.
        assert_receive {:render, ^failing}, 5_000
        assert_receive {:render, next}, 5_000
        assert next == healthy
        assert_receive {:render, ^failing}, 5_000
        :telemetry.detach("look-at-each-render")
        idle()
      end)

      assert outcomes(rows(message)) == [{"pending", nil}, {"made", nil}]
    end
  end

  describe "a post under way" do
    setup ctx do
      thumbnail_config(rescan_ms: 60_000)
      serve()
      idle()
      Map.put(ctx, :renders, watch_renders())
    end

    test "8. is left alone by a look, however new its row", ctx do
      {poster, upload, go_on} = paused_post(ctx)
      look()
      assert {[], [{"pending", nil}]} = {ctx.renders.(), outcomes([Repo.reload!(upload)])}
      go_on.()
      message = Task.await(poster)
      idle()
      assert heard(message) == [{:created, [{"pending", nil}]}, {:updated, [{"made", nil}]}]
      assert ctx.renders.() == [upload.id]
    end

    test "7. that outlasts two looks is followed by its outcome all the same", ctx do
      {poster, upload, go_on} = paused_post(ctx)
      look()
      look()
      assert ctx.renders.() == [upload.id]

      # However many images were done with since.
      thumbnail_config(max_queue: 100, max_queue_per_member: 100)
      for _ <- 1..60, do: post(ctx, [png(50_000, 50_000)])
      idle()
      go_on.()
      message = Task.await(poster)
      idle()

      assert [{:updated, made}, {:created, [{"pending", nil}]}, {:updated, made}] = heard(message)
      assert made == [{"made", nil}]
      assert ctx.renders.() == []
    end

    test "7. is followed by its outcome though the worker dies with it in the mailbox", ctx do
      thumbnail_config(retry_ms: 600)
      left_by_last_server(ctx)
      while_locked(ctx, fn -> start_server() end)

      # The first pass makes the image before its message is out.
      {poster, upload, go_on} = paused_post(ctx)
      assert eventually(fn -> outcomes([Repo.reload!(upload)]) == [{"made", nil}] end, 5_000, 10)
      idle()
      :sys.suspend(Thumbnailer)
      go_on.()
      message = Task.await(poster)
      kill_worker()
      look()
      look()

      assert heard(message) == [
               {:updated, [{"made", nil}]},
               {:created, [{"pending", nil}]},
               {:updated, [{"made", nil}]}
             ]

      assert Enum.count(ctx.renders.(), &(&1 == upload.id)) == 1
    end

    # What counts in the end: another member's open room draws it, once.
    for {name, deaths} <- [{"the worker dies", 1}, {"two workers die", 2}] do
      test "7. an open room ends with one thumbnail though #{name} around a post", ctx do
        reader = member_fixture()
        conn = TechatWeb.ConnCase.sign_in_member(Phoenix.ConnTest.build_conn(), reader)
        {:ok, room, _html} = live(conn, "/rooms/general")

        {poster, upload, go_on} = paused_post(ctx)
        # Made before its message is out: by two looks, or by the first pass
        # of a worker that replaces a dead one.
        if unquote(deaths) == 1, do: look() && look(), else: kill_worker()
        assert outcomes([Repo.reload!(upload)]) == [{"made", nil}]
        :sys.suspend(Thumbnailer)
        go_on.()
        Task.await(poster)
        kill_worker()
        assert drawn(room, upload) == {1, 1}

        # Hearing it again changes nothing.
        look()
        look()
        for _ <- 1..3, do: Thumbnails.announce(upload.id)
        assert drawn(room, upload) == {1, 1}
      end
    end

    test "7. still pending when it is handed over, as the worker dies, is made by the next",
         ctx do
      :sys.suspend(Thumbnailer)
      message = post(ctx, [image(:png, 64, 32)])
      kill_worker()
      assert heard(message) == [{:created, [{"pending", nil}]}, {:updated, [{"made", nil}]}]
    end

    test "7. is posted, and its image announced by the worker, when the rows cannot be read again",
         ctx do
      {poster, upload, go_on} = paused_post(ctx)
      look()
      look()
      assert outcomes([Repo.reload!(upload)]) == [{"made", nil}]
      :sys.suspend(Thumbnailer)
      Repo.query!("ALTER TABLE uploads RENAME TO uploads_away")

      log =
        capture_log(fn ->
          go_on.()
          send(self(), {:posted, Task.await(poster)})
        end)

      Repo.query!("ALTER TABLE uploads_away RENAME TO uploads")
      :sys.resume(Thumbnailer)
      idle()
      assert_received {:posted, message}
      assert log =~ "no such table: uploads"
      assert {:updated, [{"made", nil}]} = List.last(heard(message))
    end

    # A worker dies making the image of a post that is not out yet. Then the
    # post goes out, and its message to the worker comes later still.
    for {name, full?, busy?} <- [
          {"with room in the queue", false, false},
          {"with the queue full", true, false},
          {"with the queue full and the database busy", true, true}
        ] do
      test "4. does not have an image made again that a worker died making, #{name}", ctx do
        {poster, upload, go_on} = paused_post(ctx)
        look()
        release_jobs = hold_jobs()
        send(Thumbnailer, :look_again)
        assert_receive {:held, _job, id}
        assert id == upload.id
        :sys.get_state(Thumbnailer)
        release_jobs.()
        kill_worker()
        assert ctx.renders.() == [id]
        thumbnail_config(retry_ms: 3_000)

        # The database is found busy with another image.
        if unquote(busy?) do
          :sys.suspend(Thumbnailer)
          post(ctx, [image(:png, 64, 32)])
          resume = fn -> :sys.resume(Thumbnailer) end
          while_locked(ctx, resume, fn -> :sys.suspend(Thumbnailer) end)
          assert [_] = ctx.renders.()
        end

        if unquote(full?), do: thumbnail_config(max_queue: 0)
        go_on.()
        message = Task.await(poster)
        interrupted = [{"none", "interrupted"}]

        assert heard(message) ==
                 [
                   {:updated, interrupted},
                   {:created, [{"pending", nil}]},
                   {:updated, interrupted}
                 ]

        # As when the poster had read the row just before it was marked.
        Thumbnailer.enqueue(id, ctx.member.id)
        if unquote(busy?), do: :sys.resume(Thumbnailer)
        state = :sys.get_state(Thumbnailer)
        assert state.owed == if(unquote(busy?), do: [id], else: [])
        thumbnail_config(max_queue: 50)
        look()
        look()

        assert heard(message) == [{:updated, interrupted}]
        assert outcomes(rows(message)) == interrupted
        assert ctx.renders.() == []
      end
    end

    # Later than above: the poster has read its rows, and found the image
    # still `pending`, before the worker dies.
    for {name, full?, busy?} <- [
          {"with room in the queue", false, false},
          {"with the queue full", true, false},
          {"with the queue full and the database busy", true, true}
        ] do
      test "4. nor when it was handed over from an earlier read, #{name}", ctx do
        {poster, upload, go_on} = paused_post(ctx)
        look()
        release_jobs = hold_jobs()
        send(Thumbnailer, :look_again)
        assert_receive {:held, _job, id}
        assert id == upload.id
        hand_over = pause_at_query(poster.pid, ~r/"thumbnail_status" != 'pending'/)
        go_on.()
        assert_receive {:paused_at_query, []}, 5_000
        release_jobs.()
        kill_worker()
        assert ctx.renders.() == [id]
        thumbnail_config(retry_ms: 3_000)

        if unquote(busy?) do
          :sys.suspend(Thumbnailer)
          post(ctx, [image(:png, 64, 32)])
          resume = fn -> :sys.resume(Thumbnailer) end
          while_locked(ctx, resume, fn -> :sys.suspend(Thumbnailer) end)
          assert [_] = ctx.renders.()
        end

        if unquote(full?), do: thumbnail_config(max_queue: 0)
        hand_over.()
        message = Task.await(poster)
        if unquote(busy?), do: :sys.resume(Thumbnailer)
        state = :sys.get_state(Thumbnailer)
        assert state.owed == if(unquote(busy?), do: [id], else: [])
        thumbnail_config(max_queue: 50)
        look()
        look()

        interrupted = [{"none", "interrupted"}]

        assert heard(message) ==
                 [
                   {:created, [{"pending", nil}]},
                   {:updated, interrupted},
                   {:updated, interrupted}
                 ]

        assert outcomes(rows(message)) == interrupted
        assert ctx.renders.() == []
      end
    end

    # The same with nothing set for the test: the member's 20 places are
    # taken by two posts of ten images while another image is being made.
    for {name, busy?} <- [{"full", false}, {"full and the database busy", true}] do
      test "4. nor with the ordinary limits, the member's lane #{name}", ctx do
        assert Thumbnails.max_queue_per_member() == 20
        {poster, upload, go_on} = paused_post(ctx)
        id = upload.id
        look()
        release_jobs = hold_jobs()
        send(Thumbnailer, :look_again)
        assert_receive {:held, _job, ^id}
        hand_over = pause_at_query(poster.pid, ~r/"thumbnail_status" != 'pending'/)
        go_on.()
        assert_receive {:paused_at_query, []}, 5_000
        release_jobs.()
        kill_worker()
        # Told by the next worker, and out of the way: what counts below is
        # what the hand-over brings.
        assert_received {:message_updated, %{uploads: [%{id: ^id} = told]}}
        assert outcomes([told]) == [{"none", "interrupted"}]
        assert ctx.renders.() == [id]

        finish_render = hold_next_render()
        others = [post(ctx, [image(:png, 64, 32)])]
        assert eventually(fn -> :sys.get_state(Thumbnailer).running != nil end, 5_000, 5)
        others = others ++ for _ <- 1..2, do: post(ctx, for(_ <- 1..10, do: image(:png, 16, 8)))
        assert %{waiting: 20} = :sys.get_state(Thumbnailer)

        if unquote(busy?) do
          while_locked(ctx, finish_render, fn ->
            hand_over.()

            assert eventually(
                     fn -> id in :sys.get_state(Thumbnailer).owed end,
                     5_000,
                     5
                   )
          end)
        else
          hand_over.()
          # Told so again, with the queue still full.
          assert_receive {:message_updated, %{uploads: [%{id: ^id} = told]}}, 5_000
          assert outcomes([told]) == [{"none", "interrupted"}]
          assert %{waiting: 20} = :sys.get_state(Thumbnailer)
          finish_render.()
        end

        message = Task.await(poster)
        idle()
        look()
        look()
        assert outcomes(rows(message)) == [{"none", "interrupted"}]
        assert id not in ctx.renders.()

        # Without the update received above, when the database was not busy.
        assert heard(message) ==
                 [
                   {:created, [{"pending", nil}]}
                   | if(unquote(busy?), do: [{:updated, [{"none", "interrupted"}]}], else: [])
                 ]

        for other <- others,
            outcome <- outcomes(rows(other)),
            do: assert(outcome == {"made", nil})
      end
    end

    test "7. that finds the queue full and the database busy is too", ctx do
      thumbnail_config(retry_ms: 3_000)
      :sys.suspend(Thumbnailer)
      other = post(ctx, [image(:png, 64, 32)])

      while_locked(ctx, fn -> :sys.resume(Thumbnailer) end, fn -> :sys.suspend(Thumbnailer) end)
      thumbnail_config(max_queue: 0)
      message = post(ctx, [image(:png, 64, 32)])
      :sys.resume(Thumbnailer)
      assert %{owed: [_]} = :sys.get_state(Thumbnailer)
      thumbnail_config(max_queue: 50)
      idle()
      assert {:updated, [{"made", nil}]} = List.last(heard(message))
      assert outcomes(rows(other)) == [{"made", nil}]
    end
  end

  # Counts what this process asks in vain, telling whoever `:tell` names.
  defp count_failed_asks do
    test = self()
    id = "asks-#{System.unique_integer()}"
    count = :counters.new(1, [])

    :telemetry.attach(
      id,
      [:techat, :repo, :query],
      fn _, _, %{result: {status, _}}, _ ->
        if self() == test and status == :error do
          :counters.add(count, 1, 1)
          if pid = Process.get(:tell), do: send(pid, :failed_ask)
        end
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)
    fn -> :counters.get(count, 1) end
  end

  # As when it crashes: its supervisor starts the next.
  defp kill_worker do
    worker = Process.whereis(Thumbnailer)
    ref = Process.monitor(worker)
    Process.exit(worker, :kill)
    assert_receive {:DOWN, ^ref, _, _, _}
    wait_for_worker(worker)
    idle()
  end

  # A server that is told to stop (`terminate/2`), unlike one that dies.
  describe "a normal stop" do
    test "sets back the image being made, which the next start makes", ctx do
      serve()
      release_jobs = hold_jobs()
      message = post(ctx, [image(:png, 64, 32)])
      assert_receive {:held, job, _id}
      ref = Process.monitor(job)

      stop_supervised!(Thumbnailer)
      # The image is let go of before its row says that it may be tried again.
      assert_received {:DOWN, ^ref, _, _, :killed}
      assert outcomes(rows(message)) == [{"none", "queue_full"}]

      release_jobs.()
      serve()
      idle()
      assert outcomes(rows(message)) == [{"made", nil}]
    end

    test "sets back every image waiting behind it (#228)", ctx do
      thumbnail_config(max_queue: 3)
      serve()
      release_jobs = hold_jobs()
      # More than the queue holds, and one it has not read the message about.
      messages = for _ <- 1..6, do: post(ctx, [image(:png, 64, 32)])
      assert_receive {:held, _job, _id}
      :sys.get_state(Thumbnailer)
      :sys.suspend(Thumbnailer)
      last = post(ctx, [image(:png, 64, 32)])

      stop_supervised!(Thumbnailer)
      release_jobs.()

      for message <- [last | messages],
          do: assert(outcomes(rows(message)) == [{"none", "queue_full"}])

      serve()
      idle()
      for message <- [last | messages], do: assert(outcomes(rows(message)) == [{"made", nil}])
    end

    # It marks two for the first message: the one that found the database busy,
    # and the first of those that waited behind it.
    for {place, marked} <- [{"at its first image", 2}, {"part way", 20}] do
      test "as it catches up with many images, #{place}, loses none of them (#212)", ctx do
        thumbnail_config(max_queue: 5, max_queue_per_member: 3, retry_ms: 60_000)
        serve()
        release_jobs = hold_jobs()
        :sys.suspend(Thumbnailer)
        messages = for _ <- 1..12, do: post(ctx, for(_ <- 1..5, do: image(:png, 16, 8)))
        look = fn -> :sys.get_state(Thumbnailer) end
        while_locked(ctx, fn -> :sys.resume(Thumbnailer) end, look)
        assert length(look.().owed) > unquote(marked) + 10

        stop_after_marking(unquote(marked))
        release_jobs.()

        # The stop came before the rest were marked one by one.
        refute_received {:marked, unquote(marked + 1)}
        uploads = Enum.flat_map(messages, &rows/1)
        assert Enum.uniq(outcomes(uploads)) == [{"none", "queue_full"}]

        renders = watch_renders()
        serve()
        idle()
        assert Enum.uniq(outcomes(Enum.flat_map(messages, &rows/1))) == [{"made", nil}]
        assert Enum.sort(renders.()) == Enum.map(uploads, & &1.id)
      end
    end

    test "leaves what the server before it left, and what a worker died making", ctx do
      left = left_by_last_server(ctx)

      # Neither can be marked before the stop.
      Repo.query!("""
      CREATE TRIGGER refuse BEFORE UPDATE ON uploads
      WHEN NEW.thumbnail_reason = 'interrupted'
      BEGIN SELECT RAISE(ABORT, 'database or disk is full'); END
      """)

      capture_log(fn ->
        serve()
        idle()
        release_jobs = hold_jobs()
        died = post(ctx, [image(:png, 64, 32)])
        assert_receive {:held, _job, id}
        kill_worker()
        release_jobs.()
        assert [%{id: ^id}] = rows(died)
        stop_supervised!(Thumbnailer)
        assert outcomes(rows(left)) == [{"pending", nil}]
        assert outcomes(rows(died)) == [{"pending", nil}]
        Repo.query!("DROP TRIGGER refuse")
        serve()
        idle()
        assert outcomes(rows(left)) == [{"none", "interrupted"}]
        assert outcomes(rows(died)) == [{"none", "interrupted"}]
      end)
    end

    test "leaves the row when the database refuses: the next start sets the image aside", ctx do
      serve()
      release_jobs = hold_jobs()
      message = post(ctx, [image(:png, 64, 32)])
      assert_receive {:held, _job, _id}
      refuse_updates(hd(rows(message)))
      assert capture_log(fn -> stop_supervised!(Thumbnailer) end) =~ "disk is full"
      assert outcomes(rows(message)) == [{"pending", nil}]
      Repo.query!("DROP TRIGGER refuse")
      release_jobs.()
      serve()
      idle()
      assert outcomes(rows(message)) == [{"none", "interrupted"}]
    end

    test "does not try again an image that took too long and could not be saved so", ctx do
      thumbnail_config(timeout_ms: 300, retry_ms: 60_000)
      serve()
      hold_jobs()
      [slow, behind] = for _ <- 1..2, do: post(ctx, [image(:png, 64, 32)])
      assert_receive {:held, _job, _id}
      while_locked(ctx, fn -> :ok end)
      stop_supervised!(Thumbnailer)
      assert outcomes(rows(slow)) == [{"pending", nil}]
      assert outcomes(rows(behind)) == [{"none", "queue_full"}]
    end

    for {name, ending, first} <- [
          {"stopped normally", ":init.stop()", {"made", nil}},
          {"killed", ":erlang.halt(9, flush: false)", {"none", "interrupted"}}
        ] do
      test "of a whole server: one #{name} as it makes an image", ctx do
        server =
          start_other([tool: false, serve: true], """
          :telemetry.attach("ends", [:techat, :thumbnail, :render], fn _, _, _, _ ->
            spawn(fn -> #{unquote(ending)} end)
            Process.sleep(:infinity)
          end, nil)
          """)

        Process.flag(:trap_exit, true)
        path = temp_file(image(:png, 64, 32), "one.png")
        args = [ctx.scope, ctx.general, %{"body" => ""}, [path]]

        capture_log(fn ->
          try do
            :peer.call(server, Chat, :create_message, args)
          catch
            :exit, _ -> :ended
          end
        end)

        dir = Techat.Data.dir!()
        assert eventually(fn -> not Techat.ServingLock.held?(dir) end, 20_000, 20)
        serve()
        idle()
        assert [upload] = Repo.all(Upload)
        assert outcomes([upload]) == [unquote(Macro.escape(first))]
      end
    end
  end

  # Has the worker catch up, and be told to stop as it marks its nth image.
  # The test is sent `{:marked, i}` for each image it marks by itself.
  defp stop_after_marking(n) do
    test = self()
    worker = Process.whereis(Thumbnailer)
    count = :counters.new(1, [])
    id = "stop-#{System.unique_integer()}"

    :telemetry.attach(
      id,
      [:techat, :repo, :query],
      fn _, _, %{query: query, params: params}, _ ->
        # The stop's own update is for every row at once.
        if self() == worker and query =~ ~r/^UPDATE "uploads".*"id" = \?/ and
             "queue_full" in params do
          :counters.add(count, 1, 1)
          marked = :counters.get(count, 1)
          send(test, {:marked, marked})
          if marked == n, do: receive(do: (:go_on -> :ok))
        end
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)
    send(worker, :retry)
    assert_receive {:marked, ^n}, 5_000

    # Goes on once the stop is in its mailbox, ahead of its next image.
    spawn_link(fn ->
      told? = fn ->
        {:messages, messages} = Process.info(worker, :messages)
        Enum.any?(messages, &match?({:EXIT, _, :shutdown}, &1))
      end

      assert eventually(told?, 4_000, 1)
      send(worker, :go_on)
    end)

    stop_supervised!(Thumbnailer)
  end

  # Holds the next render until the function returned is called.
  defp hold_next_render do
    test = self()
    id = "next-render-#{System.unique_integer()}"

    :telemetry.attach(
      id,
      [:techat, :thumbnail, :render],
      fn _, _, _, _ ->
        :telemetry.detach(id)
        send(test, {:render_held, self()})
        receive do: (:finish -> :ok)
      end,
      nil
    )

    fn ->
      assert_receive {:render_held, job}, 5_000
      send(job, :finish)
    end
  end

  # Pauses that process after the query, with the rows it has read.
  defp pause_at_query(pid, pattern) do
    test = self()
    id = "query-#{System.unique_integer()}"

    :telemetry.attach(
      id,
      [:techat, :repo, :query],
      fn _, _, %{query: query, result: result}, _ ->
        if self() == pid and query =~ pattern do
          {:ok, %{rows: rows}} = result
          send(test, {:paused_at_query, rows})
          receive do: (:hand_over -> :ok)
        end
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)
    fn -> send(pid, :hand_over) end
  end

  # How many buttons and thumbnails of the image the page has.
  defp drawn(room, upload) do
    html = render(room)
    count = fn text -> length(String.split(html, text)) - 1 end

    {count.(~s(id="room-upload-open-#{upload.id}")),
     count.(~s(src="/uploads/#{upload.id}/thumbnail))}
  end

  defp look do
    send(Thumbnailer, :look_again)
    idle()
  end

  # What an open page is told about the message, in order.
  defp heard(%{id: id} = message) do
    receive do
      {:message_created, %{id: ^id} = m} -> [{:created, outcomes(m.uploads)} | heard(message)]
      {:message_updated, %{id: ^id} = m} -> [{:updated, outcomes(m.uploads)} | heard(message)]
    after
      0 -> []
    end
  end

  # Another process posts an image and is paused once it has read the saved
  # message back, before it sends it out and hands the image over.
  defp paused_post(ctx) do
    test = self()
    id = "post-#{System.unique_integer()}"

    poster =
      Task.async(fn ->
        receive do: (:start -> :ok)
        Repo.checkout(fn -> post(ctx, [image(:png, 64, 32)]) end)
      end)

    :telemetry.attach(
      id,
      [:techat, :repo, :query],
      fn _, _, %{query: query}, _ ->
        if poster.pid in [self() | Process.get(:"$callers", [])] and
             query =~ ~r/^SELECT .* FROM "uploads" .*"message_id"/ do
          send(test, {:read_back, self()})
          receive do: (:go_on -> :ok)
        end
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)
    send(poster.pid, :start)
    assert_receive {:read_back, pid}, 5_000
    upload = Repo.one!(from(u in Upload, order_by: [desc: u.id], limit: 1))

    go_on = fn ->
      :telemetry.detach(id)
      send(pid, :go_on)
    end

    {poster, upload, go_on}
  end

  test "6. a pass makes each row once, whoever posted it and whether or not it can be saved",
       ctx do
    other = %{ctx | scope: Scope.for_member(member_fixture())}
    renders = watch_renders()

    capture_log(fn ->
      # Posted before the worker is there: its first pass reads them all.
      start_server(fn ->
        for _ <- 1..4, do: post(ctx, for(_ <- 1..10, do: image(:png, 16, 8)))
        [last] = rows(post(other, [image(:png, 16, 8)]))
        refuse_updates(last)
      end)

      idle()
    end)

    ids = Repo.all(from(u in Upload, order_by: u.id, select: u.id))
    assert length(ids) == 41
    assert Enum.sort(renders.()) == ids
  end

  # Several looks come while the retry waits; it is still the same worker
  # and the same timer.
  defp looks_during_retry do
    worker = Process.whereis(Thumbnailer)
    %{retry: timer} = :sys.get_state(worker)
    assert timer
    :erlang.trace(worker, true, [:receive])
    for _ <- 1..3, do: assert_receive({:trace, ^worker, :receive, :look_again}, 5_000)
    :erlang.trace(worker, false, [:receive])
    assert %{retry: ^timer} = :sys.get_state(worker)
    assert Process.whereis(Thumbnailer) == worker
  end

  defp look_at_each_render do
    test = self()

    :telemetry.attach(
      "look-at-each-render",
      [:techat, :thumbnail, :render],
      fn _, _, %{upload_id: id}, _ ->
        send(Thumbnailer, :look_again)
        send(test, {:render, id})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach("look-at-each-render") end)
  end

  # An image queued when the server it was posted to stopped.
  defp left_by_last_server(ctx) do
    :sys.suspend(Thumbnailer)
    post(ctx, [image(:png, 64, 32)])
  end

  # Runs a server's start with the worker paused after its `n`th query, then
  # after the next, until it is idle before that many. Returns how many.
  defp every_step(ctx, ending, renders, n) do
    Repo.delete_all(Upload)
    left = left_by_last_server(ctx)
    {go_on, detach} = pause_after_query(n)
    start_server()

    receive do
      {:paused, worker} ->
        fresh = post(ctx, [image(:png, 64, 32)])
        [%{id: fresh_id}] = rows(fresh)
        detach.()

        if ending == :goes_on do
          go_on.(worker)
        else
          ref = Process.monitor(worker)
          Process.exit(worker, :kill)
          assert_receive {:DOWN, ^ref, _, _, _}
          wait_for_worker(worker)
        end

        idle()
        assert {n, outcomes(rows(left))} == {n, [{"none", "interrupted"}]}
        assert {n, outcomes(rows(fresh))} == {n, [{"made", nil}]}
        assert {n, renders.()} == {n, [fresh_id]}
        assert {n, announced(fresh)} == {n, [[{"made", nil}]]}
        # At least once: a worker may die just as it had said so.
        assert {^n, [_ | _] = told} = {n, announced(left)}
        assert {n, List.last(told)} == {n, [{"none", "interrupted"}]}
        every_step(ctx, ending, renders, n + 1)
    after
      500 ->
        detach.()
        idle()
        n - 1
    end
  end

  # Only the worker started next counts: the one there now is replaced.
  defp pause_after_query(n) do
    test = self()
    id = "pause-#{System.unique_integer()}"
    old = Process.whereis(Thumbnailer)
    count = :counters.new(1, [])

    :telemetry.attach(
      id,
      [:techat, :repo, :query],
      fn _, _, _, _ ->
        if self() == Process.whereis(Thumbnailer) and self() != old do
          :counters.add(count, 1, 1)

          if :counters.get(count, 1) == n do
            send(test, {:paused, self()})
            receive do: (:go_on -> :ok)
          end
        end
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)
    {&send(&1, :go_on), fn -> :telemetry.detach(id) end}
  end
end
