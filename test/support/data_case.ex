defmodule Techat.DataCase do
  @moduledoc "Runs database tests in the SQL sandbox and imports the core fixtures."

  use ExUnit.CaseTemplate

  using do
    quote do
      alias Techat.Repo

      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import Techat.DataCase
      import Techat.AccountsFixtures
      import Techat.ChatFixtures
      import Techat.UploadsFixtures
      import Techat.WorkFixtures
    end
  end

  def scope(member), do: Techat.Accounts.Scope.for_member(member)

  # The migration tests reload modules when rolling down and back up.
  def migrate(direction, opts) do
    path = Application.app_dir(:techat, "priv/repo/migrations")

    ExUnit.CaptureIO.capture_io(:stderr, fn ->
      Ecto.Migrator.run(Techat.Repo, path, direction, Keyword.merge([log: false], opts))
    end)
  end

  setup tags do
    Techat.DataCase.setup_sandbox(tags)
    reset_limits_and_uploads()
  end

  @doc "Each test starts with fresh limiters and an empty uploads folder."
  def reset_limits_and_uploads do
    Techat.Accounts.SignInLimiter.reset()
    Techat.Chat.PostLimiter.reset()
    Techat.Chat.ActionLimiter.reset()
    Techat.Accounts.AgentLimiter.reset()
    Techat.Work.ConnectorLimiter.reset()
    Techat.Uploads.UploadLimiter.reset()
    Techat.Uploads.ByteLimiter.reset()
    File.rm_rf!(Techat.Uploads.Storage.root())
    File.rm_rf!(Techat.UploadsFixtures.test_files_dir())
    :ok
  end

  @doc """
  Sets up the sandbox based on the test tags.
  """
  def setup_sandbox(tags) do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(Techat.Repo, shared: not tags[:async])
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
    take_write_lock()
  end

  # The sandbox opens each test's transaction with a plain (deferred)
  # `BEGIN`, not the `:immediate` the app's repo uses: Ecto passes its own
  # transaction mode, and Exqlite reads that as deferred. A deferred
  # transaction that reads first (a changeset's `unsafe_validate_unique`
  # does, before its insert) holds a read snapshot, and SQLite does not wait
  # when such a transaction asks to write while another connection holds
  # the write lock (the previous test's, whose rollback runs after that test
  # has ended, or another async test's): it answers "Database busy" at once,
  # whatever `busy_timeout` says (#126). So the transaction's first
  # statement is a write that changes nothing, which takes the write lock
  # as `BEGIN IMMEDIATE` would, and that does wait, up to `busy_timeout`.
  defp take_write_lock do
    Techat.Repo.query!("UPDATE schema_migrations SET version = version WHERE 0")
    :ok
  end

  @doc """
  A helper that transforms changeset errors into a map of messages.

      assert {:error, changeset} = Accounts.create_user(%{password: "short"})
      assert "password is too short" in errors_on(changeset).password
      assert %{password: ["password is too short"]} = errors_on(changeset)

  """
  def errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end
