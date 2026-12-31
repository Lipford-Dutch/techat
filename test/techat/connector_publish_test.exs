defmodule Techat.ConnectorPublishTest do
  # `scripts/connector-publish.sh`, the job of the release that uploads the
  # connector's files, with a `gh` whose release is a folder. A dry run of
  # release.yml asks the real GitHub the same questions.
  use ExUnit.Case, async: true

  @script Path.expand("../../scripts/connector-publish.sh", __DIR__)
  @files ~w(techat-connector-darwin-amd64 techat-connector-darwin-arm64
            techat-connector-linux-amd64 techat-connector-linux-arm64
            techat-connector-windows-amd64.zip techat-connector-windows-arm64.zip)
  @all @files ++ ["SHA256SUMS"]

  # Writes down what it was asked to change. BROKEN names a file whose upload
  # GitHub says did not finish, FAIL a command that fails, and SPOIL a file
  # that arrives different. With RACE, somebody else makes the release first.
  @gh """
  #!/bin/bash
  case "$1 $2" in
    # What only connector-rehearse.sh asks.
    "api repos/"*"/releases?per_page=100") echo "$TAG" ;;
    "api repos/"*/releases/latest) [ "$FAIL" != latest ] || exit 1; echo "$TAG" ;;
    "release download") mkdir "$7"; cp "$RELEASE"/* "$7/" ;;
    "api repos/"*) [ "$FAIL" != commit ] || exit 1; echo "$NAMED" ;;
    "api --paginate")
      [ "$FAIL" != list ] || { echo "release false"; exit 1; }
      [ -d "$RELEASE" ] || exit 0
      draft="$(cat "$RELEASE.draft" 2>/dev/null || echo "$DRAFT")"
      if [ -n "$LATE" ] && [ -f "$RELEASE/SHA256SUMS" ]; then
        case "$(cat "$ASKED.looks" 2>/dev/null)" in
          "") echo 1 >"$ASKED.looks"; echo "HTTP 502" >&2; exit 1 ;;
          1) echo 2 >"$ASKED.looks"; echo "release $draft"; exit 0 ;;
        esac
      fi
      echo "release $draft"
      [ "$TWICE" = "" ] || echo "release true"
      cd "$RELEASE"
      for file in *; do
        [ -e "$file" ] || continue
        state=uploaded
        [ "$file" != "$BROKEN" ] || state=starter
        echo "asset $state sha256:$(shasum -a 256 "$file" | cut -c 1-64) $file"
      done
      ;;
    "release create")
      echo "$*" >>"$ASKED"
      mkdir "$RELEASE"
      if [ -n "$RACE" ]; then
        echo false >"$RELEASE.draft"
        exit 1
      fi
      case " $* " in
        *" --draft "*) echo true >"$RELEASE.draft" ;;
        *) echo false >"$RELEASE.draft" ;;
      esac
      [ "$FAIL" = "" ] || exit 1
      ;;
    "release edit")
      echo "$*" >>"$ASKED"
      [ "$FAIL" != edit ] || exit 1
      case " $* " in
        *" --draft=false "*) echo false >"$RELEASE.draft" ;;
        *" --draft=true "*) echo true >"$RELEASE.draft" ;;
      esac
      ;;
    "release upload")
      shift 5
      for file in "$@"; do
        [ ! -e "$RELEASE/$file" ] || { echo "$file already exists" >&2; exit 1; }
      done
      for file in "$@"; do
        echo "upload $file" >>"$ASKED"
        [ "$FAIL" != "$file" ] || exit 1
        cp "$file" "$RELEASE/"
        [ "$SPOIL" != "$file" ] || echo x >>"$RELEASE/$file"
      done
      ;;
    *) echo "asked for $*" >>"$ASKED"; exit 1 ;;
  esac
  """

  setup do
    root = Path.join(System.tmp_dir!(), "techat-publish-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(root) end)
    for dir <- ~w(bin files), do: File.mkdir_p!(Path.join(root, dir))
    File.write!(Path.join(root, "bin/gh"), @gh)
    File.chmod!(Path.join(root, "bin/gh"), 0o755)
    File.write!(Path.join(root, "bin/sleep"), "#!/bin/sh\nexit 0\n")
    File.chmod!(Path.join(root, "bin/sleep"), 0o755)
    ctx = %{root: root, files: Path.join(root, "files"), release: Path.join(root, "release")}
    build(ctx, "first ")
    ctx
  end

  defp build(ctx, text) do
    for file <- @files, do: File.write!(Path.join(ctx.files, file), text <> file)

    checksums(ctx)
  end

  defp checksums(ctx) do
    sums =
      for file <- @files do
        sum =
          :crypto.hash(:sha256, File.read!(Path.join(ctx.files, file)))
          |> Base.encode16(case: :lower)

        "#{sum}  #{file}\n"
      end

    File.write!(Path.join(ctx.files, "SHA256SUMS"), sums)
  end

  defp publish(ctx, env \\ %{}, args \\ []), do: run(ctx, @script, env, args)

  defp rehearse(ctx, env \\ %{}),
    do: run(ctx, Path.expand("../connector-rehearse.sh", @script), env, [])

  defp run(ctx, script, env, args) do
    asked = Path.join(ctx.root, "asked")
    File.write!(asked, "")

    env =
      Map.merge(
        %{
          "PATH" => "#{ctx.root}/bin:#{System.get_env("PATH")}",
          "GITHUB_REPOSITORY" => "someone/techat",
          "TAG" => "v1.0.0",
          "SHA" => "abc",
          "NAMED" => "abc",
          "RELEASE" => ctx.release,
          "ASKED" => asked,
          "DRAFT" => "false",
          "TWICE" => "",
          "FAIL" => "",
          "BROKEN" => "",
          "LATE" => "",
          "SPOIL" => "",
          "RACE" => ""
        },
        env
      )

    {said, status} =
      System.cmd("/bin/bash", [script | args] ++ [ctx.files], env: env, stderr_to_stdout: true)

    {status, said, asked |> File.read!() |> String.split("\n", trim: true)}
  end

  defp uploads(files), do: Enum.map(files, &"upload #{&1}")

  defp draft?(ctx) do
    case File.read(ctx.release <> ".draft") do
      {:ok, content} -> String.trim(content) == "true"
      {:error, _} -> false
    end
  end

  test "the release is made as a draft, gets every file, and is published not marked Latest",
       ctx do
    assert {0, said, [create | rest]} = publish(ctx)
    {uploaded, [edit]} = Enum.split(rest, -1)
    assert create =~ "release create v1.0.0 "
    assert create =~ "--draft"
    assert create =~ "--verify-tag --latest=false"
    refute create =~ "--prerelease"
    assert uploaded == uploads(@all)
    assert edit == "release edit v1.0.0 -R someone/techat --draft=false --latest=false"
    refute draft?(ctx)
    assert said =~ "ok, uploaded 7 of 7 files to v1.0.0"
  end

  test "a tag of a pre-release makes a pre-release draft and publishes without marking Latest",
       ctx do
    assert {0, _, [create | rest]} = publish(ctx, %{"TAG" => "v1.0.0-rc1"})
    {uploaded, [edit]} = Enum.split(rest, -1)
    assert create =~ "--draft"
    assert create =~ "--latest=false"
    assert create =~ "--prerelease"
    assert uploaded == uploads(@all)
    assert edit == "release edit v1.0.0-rc1 -R someone/techat --draft=false --latest=false"
    refute draft?(ctx)
  end

  test "the desktop's release is used, not edited, and its files are left alone", ctx do
    File.mkdir!(ctx.release)
    File.write!(Path.join(ctx.release, "Techat-v1.0.0-Linux-amd64.deb"), "desktop")

    assert {0, _, uploaded} = publish(ctx)
    assert uploaded == uploads(@all)
    assert File.read!(Path.join(ctx.release, "Techat-v1.0.0-Linux-amd64.deb")) == "desktop"
  end

  test "a release that the desktop's run makes at the same moment is used and not edited", ctx do
    assert {0, _, [_create | uploaded]} = publish(ctx, %{"RACE" => "yes"})
    assert uploaded == uploads(@all)
    refute draft?(ctx)
  end

  test "a second run with the same files uploads nothing and does not edit", ctx do
    assert {0, _, _} = publish(ctx)
    assert {0, said, []} = publish(ctx)
    assert said =~ "uploaded 0 of 7 files"
  end

  test "only what is missing goes up, and a mid-upload failure leaves the release a draft until retried",
       ctx do
    assert {1, said, asked} = publish(ctx, %{"FAIL" => "techat-connector-linux-arm64"})
    assert said =~ "it uploads only what is missing"
    assert draft?(ctx)
    refute Enum.any?(asked, &(&1 =~ "release edit"))

    assert {0, _, rest} = publish(ctx)
    {uploaded, [edit]} = Enum.split(rest, -1)

    assert uploaded ==
             uploads(~w(techat-connector-linux-arm64 techat-connector-windows-amd64.zip
                        techat-connector-windows-arm64.zip SHA256SUMS))

    assert edit == "release edit v1.0.0 -R someone/techat --draft=false --latest=false"
    refute draft?(ctx)
  end

  test "one file that differs stops everything, and nothing is replaced", ctx do
    File.mkdir!(ctx.release)
    file = "techat-connector-windows-arm64.zip"
    File.write!(Path.join(ctx.release, file), "signed at another time")

    assert {1, said, []} = publish(ctx)
    assert said =~ "are published already and differ: #{file}. A published file is never replaced"
    assert File.ls!(ctx.release) == [file]
    assert File.read!(Path.join(ctx.release, file)) == "signed at another time"
  end

  test "an upload that GitHub says did not finish is named, not deleted", ctx do
    assert {0, _, _} = publish(ctx)
    assert {1, said, []} = publish(ctx, %{"BROKEN" => "SHA256SUMS"})
    # The last line is the one that is read.
    last = said |> String.split("\n", trim: true) |> List.last()
    assert last =~ "did not finish: SHA256SUMS. Delete each by hand"
    assert last =~ "then run the failed job again"
    refute said =~ "new version"

    # When another differs too, a new version is the only way.
    File.write!(Path.join(ctx.release, hd(@files)), "other")
    assert {1, said, []} = publish(ctx, %{"BROKEN" => "SHA256SUMS"})
    assert said |> String.split("\n", trim: true) |> List.last() =~ "release a new version"
  end

  test "after uploading, asks again after an error and an incomplete list, without uploading twice",
       ctx do
    assert {0, said, [_create | rest]} = publish(ctx, %{"LATE" => "yes"})
    {uploaded, [edit]} = Enum.split(rest, -1)
    assert said =~ "HTTP 502"
    assert said =~ "uploaded 7 of 7 files"
    assert uploaded == uploads(@all)
    assert edit == "release edit v1.0.0 -R someone/techat --draft=false --latest=false"
    refute draft?(ctx)
  end

  test "the final check counts an unfinished upload even when its digest matches, leaving the release a draft",
       ctx do
    assert {1, said, [_create | uploaded]} = publish(ctx, %{"BROKEN" => "SHA256SUMS"})
    assert uploaded == uploads(@all)
    assert said =~ "does not have every file as it was built"
    assert draft?(ctx)
  end

  test "an empty connector stops before creating a release, even with a matching checksum", ctx do
    file = List.last(@files)
    File.write!(Path.join(ctx.files, file), "")
    checksums(ctx)

    assert {1, said, []} = publish(ctx)
    assert said =~ "#{file} is empty"
    refute File.exists?(ctx.release)
  end

  test "a file that arrives different is said, and the release stays a draft", ctx do
    assert {1, said, asked} = publish(ctx, %{"SPOIL" => "techat-connector-linux-amd64"})
    assert said =~ "does not have every file as it was built"
    refute Enum.any?(asked, &(&1 =~ "release edit"))
    assert draft?(ctx)
  end

  test "nothing changes for a moved tag, or when GitHub does not answer", ctx do
    assert {1, said, []} = publish(ctx, %{"NAMED" => "def"})
    assert said =~ "v1.0.0 is commit def now, but abc was built"
    assert {1, _, []} = publish(ctx, %{"FAIL" => "commit"})
    assert {1, said, []} = publish(ctx, %{"FAIL" => "list"})
    assert said =~ "GitHub did not say what is on the release"
    File.mkdir!(ctx.release)
    assert {1, said, []} = publish(ctx, %{"TWICE" => "yes"})
    assert said =~ "has 2 releases"
  end

  test "nothing is uploaded unless the folder holds the six files and their list", ctx do
    File.write!(Path.join(ctx.files, "more"), "")
    assert {1, _, []} = publish(ctx)
    File.rm!(Path.join(ctx.files, "more"))

    File.write!(Path.join(ctx.files, "techat-connector-linux-amd64"), "changed")
    assert {1, said, []} = publish(ctx)
    assert said =~ "SHA256SUMS is not of these files"

    build(ctx, "first ")
    File.write!(Path.join(ctx.files, "SHA256SUMS"), "")
    assert {1, said, []} = publish(ctx)
    assert said =~ "does not list the six files"
  end

  test "a pre-existing draft is published once its files are read back", ctx do
    File.mkdir!(ctx.release)
    assert {0, said, rest} = publish(ctx, %{"DRAFT" => "true"})
    {uploaded, [edit]} = Enum.split(rest, -1)
    assert uploaded == uploads(@all)
    assert edit == "release edit v1.0.0 -R someone/techat --draft=false --latest=false"
    assert said =~ "ok, uploaded 7 of 7 files to v1.0.0"
    refute draft?(ctx)
  end

  test "a failed publish exits non-zero, advises checking state, and a retry publishes it",
       ctx do
    assert {1, said, _} = publish(ctx, %{"FAIL" => "edit"})
    assert said =~ "publishing the draft release could not be confirmed"
    assert said =~ "Check the release state"
    assert draft?(ctx)

    assert {0, said, [edit]} = publish(ctx)
    assert edit == "release edit v1.0.0 -R someone/techat --draft=false --latest=false"
    assert said =~ "uploaded 0 of 7 files"
    refute draft?(ctx)
  end

  test "a dry run says what it would do and changes nothing", ctx do
    assert {0, said, []} = publish(ctx, %{}, ["--dry-run"])

    assert said =~
             "would make the draft release v1.0.0, and publish it not marked Latest once its files are read back"

    assert said =~ "would upload 7 of 7 files"
    refute File.exists?(ctx.release)

    File.mkdir!(ctx.release)
    assert {0, said, []} = publish(ctx, %{"DRAFT" => "true"}, ["--dry-run"])

    assert said =~
             "would publish the draft release v1.0.0, not marked Latest, once its files are read back"

    File.rm_rf!(ctx.release)

    assert {0, _, _} = publish(ctx)
    assert {0, said, []} = publish(ctx, %{}, ["--dry-run"])
    assert said =~ "would upload 0 of 7 files"
    refute said =~ "would publish"
    build(ctx, "second ")
    assert {1, _, []} = publish(ctx, %{}, ["--dry-run"])
  end

  describe "connector-rehearse.sh" do
    setup ctx do
      git = Path.join(ctx.root, "bin/git")
      File.write!(git, "#!/bin/sh\nprintf 'abc\\trefs/tags/v1.0.0\\n'\n")
      File.chmod!(git, 0o755)
      assert {0, _, _} = publish(ctx)
      build(ctx, "second ")
      ctx
    end

    test "is ok when the release's files are left alone and this build's refused", ctx do
      assert {0, said, []} = rehearse(ctx)
      assert said =~ "would upload 0 of 7 files"
      assert said =~ "GitHub says Latest is v1.0.0."
      assert said =~ "connector-rehearse: ok"
    end

    test "is red when this build's files would not be refused, or GitHub does not answer", ctx do
      assert {1, said, []} = rehearse(ctx, %{"FAIL" => "latest"})
      assert said =~ "did not say which release is Latest"
      refute said =~ "connector-rehearse: ok"
      assert {1, _, []} = rehearse(ctx, %{"FAIL" => "list"})
      build(ctx, "first ")
      assert {1, said, []} = rehearse(ctx)
      assert said =~ "other files were not refused"
    end
  end
end
