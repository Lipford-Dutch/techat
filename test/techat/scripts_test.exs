defmodule Techat.ScriptsTest do
  # The bash of macOS (3.2) ends with 0 when a script stops on a variable that
  # is not set and has a trap on EXIT, so a check could stop part way and
  # pass. Each script runs here as it stands up to its trap, with /bin/bash,
  # and then one line more.
  use ExUnit.Case, async: true

  @scripts Path.expand("../../scripts", __DIR__)

  # Each script, and what its last lines do to pass.
  @passes %{
    "accept.sh" => "finished=yes",
    "browser-check.sh" => "status=0",
    "connector-rehearse.sh" => "finished=yes",
    "desktop-package-test.sh" => "finished=yes",
    "docker-check.sh" => "cleanup\ntrap - EXIT",
    "release-tag-test.sh" => "finished=yes"
  }

  test "every script with a trap on EXIT is checked here" do
    trapped =
      for path <- Path.wildcard(Path.join(@scripts, "*.sh")),
          File.read!(path) =~ ~r/^trap .*EXIT$/m,
          do: Path.basename(path)

    assert Enum.sort(trapped) == Enum.sort(Map.keys(@passes))
  end

  for {name, pass} <- @passes do
    test "#{name} passes only at its end" do
      script = File.read!(Path.join(@scripts, unquote(name)))
      [head] = Regex.run(~r/\A.*?^trap [^\n]*EXIT\n/ms, script)
      assert_passes_only_with(head, unquote(pass))
    end
  end

  test "accept.sh's backup and restore job passes only at its end" do
    script = File.read!(Path.join(@scripts, "accept.sh"))
    [head] = Regex.run(~r/^m12_checks\(\) \{\n.*?^  trap [^\n]*EXIT\n/ms, script)
    [_, last] = Regex.run(~r/^m12_checks\(\) \{\n.*?([^\n]*)\n\}\n/ms, script)
    # In a shell of its own, as start_job runs it.
    job = "set -eu\nfinished=\"\"\n#{head}"
    assert_passes_only_with(job, last, "\n}\nm12_checks &\nwait $!")
  end

  # `gh` is a stand-in that writes down what it is asked; nothing is sent.
  describe "weekly-build-failed.sh" do
    test "opens an issue with the run and the end of the log" do
      assert {0, [list, create]} = weekly("", "couldn't fetch it\n```\n$(touch x) `y` @someone")
      assert list =~ "issue|list|--state|open|--author|app/github-actions|"

      assert create ==
               "issue|create|--title|The weekly image build failed|--body|" <>
                 "The weekly build of the image from source failed: https://example.com/runs/1\n\n" <>
                 "The end of its log:\n\n" <>
                 "    couldn't fetch it\n    ```\n    $(touch x) `y` @someone|"
    end

    test "adds a comment to the one that is open" do
      assert {0, [_list, comment]} = weekly("12", "")

      assert comment ==
               "issue|comment|12|--body|" <>
                 "The weekly build of the image from source failed: https://example.com/runs/1\n\n" <>
                 "Its log is there.|"
    end

    test "is red when GitHub cannot be asked, and opens nothing" do
      assert {1, [_list]} = weekly("fail", "x")
    end
  end

  defp weekly(open, said) do
    dir = Path.join(System.tmp_dir!(), "techat-scripts-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    File.mkdir_p!(dir)
    gh = Path.join(dir, "gh")

    File.write!(gh, """
    #!/bin/sh
    { printf '%s|' "$@"; printf '\\0'; } >>"$ASKED"
    [ "$2" != list ] || { [ "$OPEN" != fail ] || exit 1; echo "$OPEN"; }
    """)

    File.chmod!(gh, 0o755)
    asked = Path.join(dir, "asked")

    {_, status} =
      System.cmd("/bin/bash", [Path.join(@scripts, "weekly-build-failed.sh")],
        env: [
          {"PATH", "#{dir}:#{System.get_env("PATH")}"},
          {"ASKED", asked},
          {"OPEN", open},
          {"SAID", said},
          {"RUN_URL", "https://example.com/runs/1"}
        ],
        stderr_to_stdout: true
      )

    {status, asked |> File.read!() |> String.split("\0", trim: true)}
  end

  defp assert_passes_only_with(head, pass, rest \\ "") do
    {output, status} = run(head, ~s(: "$never_set") <> rest)
    assert output =~ "never_set: unbound variable"
    assert status != 0

    assert {_, 3} = run(head, "exit 3" <> rest)
    assert {_, 0} = run(head, pass <> rest)
  end

  # The functions the traps call come after them, or from app-helpers.sh; the
  # programs the scripts start do nothing here.
  defp run(head, line) do
    dir = Path.join(System.tmp_dir!(), "techat-scripts-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    File.mkdir_p!(Path.join(dir, "scripts"))
    File.mkdir_p!(Path.join(dir, "bin"))

    for program <- ~w(docker mix) do
      path = Path.join([dir, "bin", program])
      File.write!(path, "#!/bin/sh\n")
      File.chmod!(path, 0o755)
    end

    copy = Path.join([dir, "scripts", "check.sh"])

    File.write!(
      copy,
      "stop_app() { :; }\nstop_jobs() { :; }\nstop_connector() { :; }\n#{head}#{line}\n"
    )

    System.cmd("/bin/bash", [copy],
      env: [{"PATH", "#{dir}/bin:#{System.get_env("PATH")}"}, {"TMPDIR", dir}],
      stderr_to_stdout: true
    )
  end
end
