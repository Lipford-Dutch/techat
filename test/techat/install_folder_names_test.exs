defmodule Techat.InstallFolderNamesTest do
  @moduledoc """
  techat installed in a folder with brackets or braces in its name runs its
  migrations and starts (#238), and stops with a clear message if they could
  not be found.

  Not `async`: it starts one Erlang VM after another.
  """
  use ExUnit.Case, async: false

  alias Techat.Backup
  alias Techat.Backup.Database

  # What a release's VM does, from the copy of techat in `folder`: the server
  # (which says what `/setup` answered) or a `techatctl` command.
  @run """
  [folder, env | args] = System.argv()
  for path <- :code.get_path(), Path.basename(Path.dirname(path)) == "techat",
      do: :code.del_path(path)
  true = :code.add_patha(String.to_charlist(Path.join(folder, "lib/techat/ebin")))
  for {k, v} <- :erlang.binary_to_term(File.read!(env)), do: Application.put_env(:techat, k, v)
  put = fn key, change ->
    Application.put_env(:techat, key, change.(Application.get_env(:techat, key)))
  end
  put.(Techat.Repo, &Keyword.delete(&1, :pool))

  if args == ["server"] do
    put.(TechatWeb.Endpoint, &Keyword.merge(&1, server: true, http: [ip: {127, 0, 0, 1}, port: 0]))
    {:ok, _} = Application.ensure_all_started([:techat, :inets])
    {:ok, {_, port}} = TechatWeb.Endpoint.server_info(:http)
    url = String.to_charlist("http://127.0.0.1:" <> Integer.to_string(port) <> "/setup")
    {:ok, {{_, status, _}, _, _}} = :httpc.request(:get, {url, []}, [autoredirect: false], [])
    IO.puts("/setup answered " <> Integer.to_string(status))
  else
    Techat.Release.main(args)
  end
  """

  setup do
    root = Path.join(System.tmp_dir!(), "techat-install-#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf!(root) end)
    File.write!(Path.join(root, "run.exs"), @run)
    File.write!(Path.join(root, "env"), :erlang.term_to_binary(Application.get_all_env(:techat)))
    %{root: root}
  end

  for folder <- ["plain", "z[n]z", "r{x,y}l"] do
    describe "techat installed in a folder named #{folder}" do
      setup ctx do
        install(ctx, unquote(folder))
        %{run: &run(ctx, unquote(folder), &1, &2)}
      end

      test "starts on a new data folder", ctx do
        assert {said, 0} = ctx.run.("new", ["server"])
        assert said =~ "/setup answered 200"
        assert migrated(ctx, "new") == Database.migrations()
      end

      test "starts on a data folder that is in use", ctx do
        used(ctx, "used")
        assert {said, 0} = ctx.run.("used", ["server"])
        assert said =~ "/setup answered 200"
      end

      test "migrates a new data folder with techatctl migrate", ctx do
        assert {said, 0} = ctx.run.("new", ["migrate"])
        assert said =~ "Migrated."
        assert migrated(ctx, "new") == Database.migrations()
      end

      test "makes an owner and a backup", ctx do
        owner = ["owner", "--name", "Olive", "--email", "olive@example.com"]
        assert {"Created the owner Olive" <> _, 0} = ctx.run.("new", owner)

        backup = ["backup", Path.join(ctx.root, "backup.tar.gz")]
        assert {"Backed up 1 member, 1 room" <> _, 0} = ctx.run.("new", backup)
      end

      test "restores a backup", ctx do
        archive = Path.join(ctx.root, "backup.tar.gz")
        {:ok, _} = ctx |> used("used") |> Backup.create(archive)
        assert {"Restored 0 members, 1 room" <> _, 0} = ctx.run.("new", ["restore", archive])
        assert migrated(ctx, "new") == Database.migrations()
      end
    end
  end

  for {folder, beside} <- [{"r[e]l", "rel"}, {"r{e,}l", "rel"}, {"j?l", "jel"}, {"k*l", "kel"}] do
    test "an install in #{folder} uses its own migrations", ctx do
      install(ctx, unquote(folder))
      other = Path.join(install(ctx, unquote(beside)), "99991231000000_add_other.exs")

      File.write!(other, """
      defmodule Techat.Repo.Migrations.AddOther do
        use Ecto.Migration
        def change, do: create(table(:other))
      end
      """)

      used(ctx, "used")

      for _start <- 1..2 do
        assert {said, 0} = run(ctx, unquote(folder), "used", ["server"])
        assert said =~ "/setup answered 200"
        assert migrated(ctx, "used") == Database.migrations()
      end
    end
  end

  # Such as with a backslash in the folder's name.
  describe "techat that cannot find its migrations" do
    @said "of its #{length(Database.migrations())} database migrations"

    setup ctx do
      install(ctx, "back\\slash")
      old = Path.join(ctx.root, "old")
      File.mkdir_p!(old)

      Database.with_repo(Path.join(old, "techat.db"), fn pid ->
        to = Enum.at(Enum.sort(Database.migrations()), 23)
        Ecto.Migrator.run(Techat.Repo, :up, to: to, dynamic_repo: pid, log: false)
      end)

      %{run: &run(ctx, "back\\slash", &1, &2), old: old}
    end

    for data <- ["new", "old"] do
      test "does not run on a data folder that is #{data}", ctx do
        before = data_of(ctx, unquote(data))

        for args <- [["server"], ["members", "list"]] do
          assert {said, 1} = ctx.run.(unquote(data), args)
          assert said =~ "techat: refused: This techat could not find"
          assert said =~ @said
          refute said =~ "/setup answered"
        end

        assert {said, 1} = ctx.run.(unquote(data), ["migrate"])
        assert said =~ @said
        refute said =~ "Migrated."
        assert data_of(ctx, unquote(data)) == before
      end
    end

    test "restores nothing", ctx do
      archive = Path.join(ctx.root, "old.tar.gz")
      {:ok, _} = Backup.create(ctx.old, archive)
      used(ctx, "used")

      assert {"Nothing was restored: " <> said, 1} =
               ctx.run.("used", ["restore", archive, "--force"])

      assert said =~ @said
      assert migrated(ctx, "used") == Database.migrations()
      assert Path.wildcard(Path.join(ctx.root, "used/before-restore-*")) == []
    end

    test "says so when it has none at all", ctx do
      File.rm_rf!(install(ctx, "none"))

      assert {said, 1} = run(ctx, "none", "new", ["server"])
      assert said =~ "techat: refused: This techat could not find any of its database migrations"
      assert {said, 1} = run(ctx, "none", "new", ["migrate"])
      assert said =~ "could not find any of its database migrations"
      refute said =~ "Migrated."
    end
  end

  defp data_of(ctx, data) do
    if File.exists?(Path.join([ctx.root, data, "techat.db"])), do: migrated(ctx, data), else: []
  end

  # A data folder techat has run on. Returns its path.
  defp used(ctx, data) do
    dir = Path.join(ctx.root, data)
    File.mkdir_p!(dir)
    {:ok, _, _} = Database.migrate(Path.join(dir, "techat.db"))
    dir
  end

  # A copy of techat as a release lays it out. Returns its migrations' folder.
  defp install(ctx, folder) do
    app = Path.join([ctx.root, folder, "lib/techat"])
    File.mkdir_p!(Path.join(app, "priv"))
    File.cp_r!(Application.app_dir(:techat, "ebin"), Path.join(app, "ebin"))
    File.cp_r!(Application.app_dir(:techat, "priv/repo"), Path.join(app, "priv/repo"))
    Path.join(app, "priv/repo/migrations")
  end

  defp run(ctx, folder, data, args) do
    paths = Enum.flat_map(:code.get_path(), &["-pa", List.to_string(&1)])
    script = [Path.join(ctx.root, "run.exs"), Path.join(ctx.root, folder)]

    # The password `owner` reads; nothing else reads standard input.
    System.cmd(
      "/bin/sh",
      ["-c", ~s(echo "a long pass phrase" | "$@" 2>&1), "sh", System.find_executable("elixir")] ++
        paths ++ script ++ [Path.join(ctx.root, "env") | args],
      env: [{"TECHAT_DATA", Path.join(ctx.root, data)}, {"RELEASE_NAME", "techat"}]
    )
  end

  defp migrated(ctx, data) do
    Database.with_repo(Path.join([ctx.root, data, "techat.db"]), fn _ ->
      %{rows: rows} =
        Techat.Repo.query!("SELECT version FROM schema_migrations ORDER BY version")

      List.flatten(rows)
    end)
  end
end
