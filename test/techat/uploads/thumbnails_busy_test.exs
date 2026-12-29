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

  import Ecto.Query, only: [from: 2]
  import ExUnit.CaptureLog
  import Techat.{AccountsFixtures, ImageFixtures, UploadsFixtures}

  alias Ecto.Adapters.SQL.Sandbox
  alias Exqlite.Sqlite3
  alias Techat.Accounts.Scope
  alias Techat.{Chat, Repo}
  alias Techat.Uploads.{Storage, Thumbnailer, Upload}

  setup_all do
    root = Path.join(System.tmp_dir!(), "techat-busy-test-#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    db = Path.join(root, "techat.db")
    {:ok, _, _} = Techat.Backup.Database.migrate(db)

    :ok = Supervisor.terminate_child(Techat.Supervisor, Repo)

    on_exit(fn ->
      {:ok, _} = Supervisor.restart_child(Techat.Supervisor, Repo)
      Sandbox.mode(Repo, :manual)
      File.rm_rf!(root)
    end)

    start_supervised!(
      {Repo, database: db, pool: DBConnection.ConnectionPool, pool_size: 3, busy_timeout: 20}
    )

    %{db: db}
  end

  # After `setup_all` above, so its worker stops before the repo does.
  use Techat.ThumbnailCase

  setup %{db: db} do
    Techat.DataCase.reset_limits_and_uploads()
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
    %{scope: Scope.for_member(member), general: general, lock: lock}
  end

  defp post(ctx, contents) do
    files = for {bytes, i} <- Enum.with_index(contents), do: temp_file(bytes, "#{i}.png")
    {:ok, message} = Chat.create_message(ctx.scope, ctx.general, %{"body" => ""}, files)
    message
  end

  defp rows(message),
    do: Repo.all(from(u in Upload, where: u.message_id == ^message.id, order_by: u.id))

  # Runs `fun` with SQLite's write lock held by another connection until
  # the worker has been told `times` times that the database is busy.
  defp while_locked(ctx, times \\ 1, fun) do
    capture_log(fn ->
      :ok = Sqlite3.execute(ctx.lock, "BEGIN IMMEDIATE")
      fun.()
      for _ <- 1..times, do: assert_receive({:query, :error, "UPDATE" <> _})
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
    while_locked(ctx, 3, fn -> send(self(), {:run, run.()}) end)
    assert_received {:run, task}
    assert Task.await(task) == :made
  end

  test "a server's start marks what the last one left once the database is free", ctx do
    start_supervised!({Techat.ServingLock, name: Techat.ServingLock})
    :sys.suspend(Thumbnailer)
    left = post(ctx, [image(:png, 64, 32)])
    while_locked(ctx, fn -> restart_worker() end)
    assert_announced(left, [{"none", "interrupted"}])

    # The worker alone restarted: what was queued is made.
    :sys.suspend(Thumbnailer)
    queued = post(ctx, [image(:png, 64, 32)])
    restart_worker()
    assert_announced(queued, [{"made", nil}])
  end

  test "an outcome saved by a worker killed before it announced it is announced by the next",
       ctx do
    start_supervised!({Techat.ServingLock, name: Techat.ServingLock})
    restart_worker()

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
      fn _, _, %{query: query}, _ ->
        if self() == worker and query =~ ~r/^UPDATE "uploads"/ do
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
end
