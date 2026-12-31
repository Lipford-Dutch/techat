defmodule Techat.ReleaseWorkflowsTest do
  # What no dry run of the release workflows shows: these parts run on a tag.
  use ExUnit.Case, async: true

  @root Path.expand("../..", __DIR__)

  test "whatever makes or publishes a release does not mark it Latest" do
    lines =
      for dir <- [".github/workflows/*.yml", "scripts/*.sh"],
          path <- Path.wildcard(Path.join(@root, dir), match_dot: true),
          line <- path |> File.read!() |> String.replace("\\\n", " ") |> String.split("\n"),
          not String.starts_with?(String.trim_leading(line), "#"),
          do: {Path.basename(path), line}

    made =
      for {name, line} <- lines,
          line =~ ~r/\bgh release create\b|^\s*release create\b/,
          do: {name, line}

    assert Enum.frequencies_by(made, &elem(&1, 0)) ==
             %{"connector-publish.sh" => 1, "desktop-attach.sh" => 1}

    for {name, line} <- made, do: assert(line =~ ~r/ --latest=false(\s|$)/, "#{name}: #{line}")

    published =
      for {name, line} <- lines,
          line =~ ~r/(\bgh release edit\b|^\s*release edit\b).*--draft=false/,
          do: {name, line}

    assert Enum.frequencies_by(published, &elem(&1, 0)) == %{"connector-publish.sh" => 1}

    for {name, line} <- published,
        do: assert(line =~ ~r/ --latest=false(\s|$)/, "#{name}: #{line}")
  end

  test "only attach can write to the desktop release" do
    {jobs, writes} = workflow("release-desktop.yml")
    assert writes == [{"attach", "contents: write"}]

    for [name, job] <- jobs do
      refute job =~ "gh release create"
      assert job =~ "bash scripts/desktop-attach.sh" == (name == "  attach:\n")
    end
  end

  defp workflow(file) do
    [top, jobs] =
      @root
      |> Path.join(".github/workflows/#{file}")
      |> File.read!()
      |> String.split("\njobs:\n")

    assert top =~ ~r/^permissions:\n  contents: read\n/m
    refute top =~ ~r/: write\b|write-all/

    # Each job's name, then its text.
    jobs =
      Regex.split(~r/^  ([a-z-]+):\n/m, jobs, include_captures: true, trim: true)
      |> Enum.chunk_every(2)

    writes =
      for [name, text] <- jobs,
          [_, what] <- Regex.scan(~r/^\s+([a-z-]+: write|permissions: \S+)/m, text),
          do: {name |> String.trim() |> String.trim(":"), what}

    {jobs, writes}
  end

  test "in release.yml only `publish` may write to the release, and it builds nothing" do
    {jobs, writes} = workflow("release.yml")
    assert writes == [{"publish", "contents: write"}, {"image", "packages: write"}]

    [_, publish] = Enum.find(jobs, &(hd(&1) == "  publish:\n"))
    assert publish =~ "if: github.event_name == 'push'\n"
    assert publish =~ "run: bash scripts/connector-publish.sh files\n"
    refute publish =~ ~r/go build|connector-build/
  end

  test "release.yml publish and release-desktop.yml attach share a per-tag concurrency group" do
    {release_jobs, _} = workflow("release.yml")
    [_, publish] = Enum.find(release_jobs, &(hd(&1) == "  publish:\n"))

    assert publish =~
             """
                 concurrency:
                   group: release-publish-${{ github.ref_name }}
                   cancel-in-progress: false
             """

    {desktop_jobs, _} = workflow("release-desktop.yml")
    [_, attach] = Enum.find(desktop_jobs, &(hd(&1) == "  attach:\n"))

    assert attach =~
             """
                 concurrency:
                   group: release-publish-${{ inputs.release_tag || (startsWith(github.ref, 'refs/tags/v') && github.ref_name) || github.run_id }}
                   cancel-in-progress: false
             """
  end

  test "connector-rehearse.sh passes only at its last line" do
    lines =
      @root
      |> Path.join("scripts/connector-rehearse.sh")
      |> File.read!()
      |> String.split("\n", trim: true)

    assert "trap cleanup EXIT" in lines
    assert List.last(lines) == "finished=yes"
    assert Enum.count(lines, &(&1 =~ "finished=yes")) == 1
  end
end
