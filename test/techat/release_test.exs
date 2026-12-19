defmodule Techat.ReleaseTest do
  # What `techatctl` prints, where, and its exit status (`Techat.Release.outcome/1`).
  use Techat.DataCase

  alias Techat.Release

  @usage_cases [
    [],
    ["--help"],
    ["-h"],
    ["bogus"],
    ["agent"],
    ["agent", "--help"],
    ["agent", "add"],
    ["agent", "add", "--owner", "a@example.com"],
    ["agent", "add", "--owner", "a@example.com", "--name", "X", "--extra", "y"],
    ["agent", "revoke"],
    ["agent", "list", "extra"],
    ["owner"],
    ["owner", "--name", "Sam"],
    ["search"],
    ["push-keys", "--rotat"],
    ["backup"],
    ["backup", ""],
    ["backup", "a", "b"],
    ["restore"],
    ["restore", "file", "--forc"],
    ["restore", "file", "--force", "--force"],
    ["restore", "file", "--keep"],
    ["outbound"],
    ["outbound", "stop"],
    ["token"],
    ["token", "add", "--owner", "a@example.com"],
    ["token", "list"],
    ["token", "revoke", "1"],
    ["restore", "--force", "file"],
    ["migrate", "now"]
  ]

  for args <- @usage_cases do
    test "#{inspect(args)} prints the usage on standard error and exits 2" do
      assert {2, :stderr, text} = Release.outcome(unquote(args))
      assert text =~ "Usage: techatctl COMMAND"
    end
  end

  test "help prints the usage on standard output and exits 0" do
    assert {0, :stdio, "Usage: techatctl COMMAND" <> _} = Release.outcome(["help"])
  end

  test "version prints the VERSION file's version, the one mix.exs and backups use" do
    version = File.read!("VERSION") |> String.trim()
    assert version =~ ~r/\A\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?\z/
    assert {0, :stdio, ^version} = Release.outcome(["version"])
    assert Mix.Project.config()[:version] == version
    assert Techat.Backup.Manifest.build([], %{}, 0)["version"] == version
    refute version == "0.1.0"
  end

  test "a failure is one plain sentence on standard error, exit 1" do
    for args <- [
          ["agent", "revoke", "abc"],
          ["agent", "revoke", "99999999999999999999999"],
          ["agent", "add", "--owner", "nobody@example.com", "--name", "X"],
          ["restore", "/nonexistent/backup.tar.gz"],
          ["backup", "/nonexistent/folder/backup.tar.gz"]
        ] do
      assert {1, :stderr, text} = Release.outcome(args), inspect(args)
      refute text =~ "\n", inspect(args)
      refute text =~ "**", inspect(args)
      assert String.ends_with?(text, "."), inspect(args)
    end
  end

  test "success prints only what the guide says" do
    owner = owner_fixture(%{email: "sam@example.com"})

    assert {0, :stdio, "tca_" <> _ = token} =
             Release.outcome(~w(agent add --owner sam@example.com --name Claude))

    refute token =~ "\n"
    assert {0, :stdio, line} = Release.outcome(["agent", "list"])
    assert line =~ ~r/\A\d+\tClaude\tsam@example.com\tactive\z/
    assert {0, :stdio, "Indexed 0 messages."} = Release.outcome(["search", "rebuild"])
    assert {0, :stdio, key} = Release.outcome(["push-keys"])
    assert byte_size(key) == 87
    _ = owner
  end

  test "an exception becomes one sentence, never a stack trace" do
    # A backup over a file that is a folder fails deep in the file system.
    dir =
      Path.join(System.tmp_dir!(), "techat-release-test-#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    assert {1, :stderr, text} = Release.outcome(["backup", dir])
    refute text =~ "\n"
  end
end
