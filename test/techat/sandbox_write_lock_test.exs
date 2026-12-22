defmodule Techat.SandboxWriteLockTest do
  # #126: a test's first insert failed with "Database busy" at once, not
  # after `busy_timeout`, while another connection still held SQLite's write
  # lock. Not async: it holds the test database's write lock itself.
  use ExUnit.Case, async: false

  test "a test's transaction waits for another connection's write lock, then reads and writes" do
    path = Techat.Repo.config()[:database]
    parent = self()

    # Another connection is in a write transaction as this test starts, as
    # the previous test's is until its rollback, which runs after it ends.
    holder =
      spawn(fn ->
        {:ok, db} = Exqlite.Sqlite3.open(path)
        :ok = Exqlite.Sqlite3.execute(db, "BEGIN IMMEDIATE")
        send(parent, :locked)
        Process.sleep(300)
        :ok = Exqlite.Sqlite3.execute(db, "ROLLBACK")
        Exqlite.Sqlite3.close(db)
        send(parent, :released)
      end)

    assert_receive :locked
    ref = Process.monitor(holder)
    Techat.DataCase.setup_sandbox(%{async: false})

    # A fixture's changeset reads (`unsafe_validate_unique`) before it inserts.
    member = Techat.AccountsFixtures.member_fixture()
    assert member.id
    assert_received :released
    assert_receive {:DOWN, ^ref, :process, _, _}
  end
end
