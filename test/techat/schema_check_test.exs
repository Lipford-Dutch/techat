defmodule Techat.SchemaCheckTest do
  # An older techat on a data folder a newer one migrated: refused before
  # it migrates, serves or writes. Changes TECHAT_DATA, so not async.
  use ExUnit.Case

  alias Techat.Backup.Database
  alias Techat.{Release, SchemaCheck}

  # Under the system temp folder, never in the checkout: accept.sh refuses
  # a database made anywhere in it but TECHAT_DATA.
  setup do
    dir =
      Path.join(System.tmp_dir!(), "techat-schema-check-#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    path = Path.join(dir, "techat.db")
    {:ok, _, _} = Database.migrate(path)
    %{dir: dir, path: path, known: Database.latest_migration()}
  end

  # A row a newer techat's migration would have written.
  defp migrated_by_newer(path, version) do
    {:ok, db} = Exqlite.Sqlite3.open(path)

    :ok =
      Exqlite.Sqlite3.execute(
        db,
        "INSERT INTO schema_migrations (version, inserted_at) VALUES (#{version}, '2027-01-01 00:00:00')"
      )

    Exqlite.Sqlite3.close(db)
  end

  defp with_data(dir, fun) do
    saved = System.get_env("TECHAT_DATA")
    System.put_env("TECHAT_DATA", dir)

    try do
      fun.()
    after
      if saved, do: System.put_env("TECHAT_DATA", saved), else: System.delete_env("TECHAT_DATA")
    end
  end

  test "a database at this build's version, or none yet, is taken", %{dir: dir, path: path} do
    assert SchemaCheck.check(path) == :ok
    assert SchemaCheck.check(Path.join(dir, "not-there.db")) == :ok
  end

  test "a folder whose name has spaces, accents, # or ? is read where it is",
       %{dir: dir, known: known} do
    odd = Path.join(dir, "home dir ü #1 ?x %41")
    File.mkdir_p!(odd)
    path = Path.join(odd, "techat.db")
    {:ok, _, _} = Database.migrate(path)
    assert SchemaCheck.check(path) == :ok

    migrated_by_newer(path, known + 1)
    assert {:error, _} = SchemaCheck.check(path)
    assert File.ls!(odd) == ["techat.db"]
  end

  test "a refused start prints the marker, then the sentence, on standard error" do
    printed =
      ExUnit.CaptureIO.capture_io(:stderr, fn -> SchemaCheck.print_refusal("The sentence.") end)

    assert SchemaCheck.refusal_marker() == "techat: refused: "
    assert printed == "techat: refused: The sentence.\n"
  end

  test "file URIs escape what SQLite would read as a query or fragment" do
    assert SchemaCheck.uri("/var/lib/techat/techat.db") == "file:///var/lib/techat/techat.db"
    assert SchemaCheck.uri("/a b/#?%.db") == "file:///a%20b/%23%3F%25.db"
  end

  test "one a newer techat migrated is refused in one sentence naming both versions",
       %{path: path, known: known} do
    migrated_by_newer(path, known + 1)

    assert SchemaCheck.check(path) ==
             {:error,
              "This data folder was last opened by a newer techat (its database is at #{known + 1}, " <>
                "this techat knows up to #{known}). Install that version or newer, or restore a " <>
                "backup taken before the update; `techatctl backup` still works here, to keep " <>
                "a copy of this folder first."}
  end

  test "techatctl refuses every command that opens it, but not backup or restore",
       %{dir: dir, path: path} do
    migrated_by_newer(path, Database.latest_migration() + 1)
    {:error, sentence} = SchemaCheck.check(path)

    with_data(dir, fn ->
      for command <- [["members", "list"], ["migrate"], ["invite"]] do
        assert Release.outcome(command) == {1, :stderr, sentence}, Enum.join(command, " ")
      end

      assert {0, :stdio, _} = Release.outcome(["version"])

      refute Release.outcome(["restore", Path.join(dir, "missing.tar.gz")]) ==
               {1, :stderr, sentence}
    end)

    assert SchemaCheck.check(path) == {:error, sentence}
  end

  test "techatctl backup copies it as it is, and this build refuses to restore that backup",
       %{dir: dir, path: path, known: known} do
    migrated_by_newer(path, known + 1)
    before = File.read!(path)
    archive = Path.join(Path.dirname(dir), "newer-#{System.unique_integer([:positive])}.tar.gz")
    on_exit(fn -> File.rm(archive) end)

    with_data(dir, fn ->
      assert {0, :stdio, text} = Release.outcome(["backup", archive])
      assert text =~ "Backed up"
    end)

    assert File.read!(path) == before
    assert {:error, _} = SchemaCheck.check(path)

    elsewhere = Path.join(dir, "elsewhere")
    File.mkdir_p!(elsewhere)

    with_data(elsewhere, fn ->
      assert {1, :stderr, refused} = Release.outcome(["restore", archive])
      assert refused =~ "newer version of techat"
    end)

    refute File.exists?(Path.join(elsewhere, "techat.db"))
  end

  # The app itself, started as a server starts, in its own OS process.
  defp start_app(dir) do
    System.cmd(
      "mix",
      ["run", "--no-compile", "--no-deps-check", "-e", ~s{IO.puts("techat started")}],
      env: [{"TECHAT_DATA", dir}, {"MIX_ENV", "test"}],
      stderr_to_stdout: true
    )
  end

  test "the app refuses to start on it with exit status 1 and writes nothing, and starts on its own version",
       %{dir: dir, path: path, known: known} do
    assert {out, 0} = start_app(dir)
    assert out =~ "techat started"

    migrated_by_newer(path, known + 1)
    before = File.read!(path)
    files = File.ls!(dir) |> Enum.sort()

    assert {out, 1} = start_app(dir)
    assert out =~ "This data folder was last opened by a newer techat"
    # Its last line starts with the marker the desktop app looks for (#150).
    assert out |> String.split("\n", trim: true) |> List.last() =~
             ~r/\Atechat: refused: This data folder was last opened by a newer techat \(/

    refute out =~ "techat started"
    assert File.read!(path) == before
    assert File.ls!(dir) |> Enum.sort() == files
  end
end
