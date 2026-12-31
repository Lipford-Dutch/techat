defmodule Techat.DesktopAttachTest do
  # `scripts/desktop-attach.sh`, the last job of the desktop release, with a
  # `gh` whose release is a folder.
  use ExUnit.Case, async: true

  @script Path.expand("../../scripts/desktop-attach.sh", __DIR__)
  @sums "SHA256SUMS-desktop"
  @ends ["Linux-amd64.deb", "Linux-x86_64.AppImage", "Windows-x64-setup.exe"]
  @files Enum.sort([
           "Techat-v1.0.0-macOS-arm64-signed.dmg" | Enum.map(@ends, &"Techat-v1.0.0-#{&1}")
         ])

  # Fails, or spoils what it takes, for the command and file that FAIL and
  # SPOIL name. Writes down what it was asked to change. As the real one does,
  # `upload` takes none of its files when the release has one of that name.
  # Unlike it, it uploads one after the other and once, and knows no drafts.
  @gh """
  #!/bin/bash
  command="$2" tag="$3"
  shift 5
  [ -d "$RELEASE" ] || [ "$command" = create ] || exit 1
  case "$command" in
    view) [ "$FAIL2" != view ] || [ ! -s "$ASKED" ] || exit 1; ls "$RELEASE" ;;
    create) echo "create $tag $*" >>"$ASKED"; mkdir "$RELEASE" ;;
    upload)
      for file in "$@"; do
        [ ! -e "$RELEASE/$file" ] || { echo "$file already exists" >&2; exit 1; }
      done
      for file in "$@"; do
        echo "upload $file" >>"$ASKED"
        [ "$FAIL" != "upload $file" ] || exit 1
        cp "$file" "$RELEASE/"
        [ "$SPOIL" != "$file" ] || echo x >>"$RELEASE/$file"
      done
      ;;
    download) mkdir -p "$4"; cp "$RELEASE/$2" "$4/" ;;
    delete-asset)
      echo "delete $1" >>"$ASKED"
      [ "$FAIL2" != "delete $1" ] || exit 1
      rm "$RELEASE/$1"
      ;;
  esac
  """

  setup do
    root = Path.join(System.tmp_dir!(), "techat-attach-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(root) end)
    for dir <- ~w(scripts bin dist), do: File.mkdir_p!(Path.join(root, dir))
    File.cp!(@script, Path.join(root, "scripts/desktop-attach.sh"))
    File.write!(Path.join(root, "scripts/desktop-package.sh"), ~S([ "$TAG_MOVED" = "" ]))
    File.write!(Path.join(root, "bin/gh"), @gh)
    File.chmod!(Path.join(root, "bin/gh"), 0o755)
    for file <- @files, do: File.write!(Path.join([root, "dist", file]), "first " <> file)
    %{root: root, release: Path.join(root, "release")}
  end

  defp attach(ctx, tag, env \\ []) do
    asked = Path.join(ctx.root, "asked")
    File.write!(asked, "")

    env =
      Map.merge(
        %{
          "PATH" => "#{ctx.root}/bin:#{System.get_env("PATH")}",
          "GITHUB_REPOSITORY" => "someone/techat",
          "RELEASE" => ctx.release,
          "ASKED" => asked,
          "FAIL" => "",
          "FAIL2" => "",
          "SPOIL" => "",
          "TAG_MOVED" => ""
        },
        Map.new(env)
      )

    {said, status} =
      System.cmd("/bin/bash", [Path.join(ctx.root, "scripts/desktop-attach.sh"), tag, "dist"],
        env: env,
        stderr_to_stdout: true
      )

    {status, said, asked |> File.read!() |> String.split("\n", trim: true)}
  end

  defp on_release(ctx), do: ctx.release |> File.ls!() |> Enum.sort()

  test "a release gets the four files, and their checksums last", ctx do
    File.mkdir!(ctx.release)
    File.write!(Path.join(ctx.release, "SHA256SUMS"), "the connector's")

    assert {0, said, asked} = attach(ctx, "v1.0.0")
    assert said =~ "ok, v1.0.0 has its four desktop files"
    assert asked == Enum.map(@files ++ [@sums], &"upload #{&1}")
    assert on_release(ctx) == Enum.sort(["SHA256SUMS", @sums | @files])

    lines = Path.join(ctx.release, @sums) |> File.read!() |> String.split("\n", trim: true)

    assert lines ==
             for(
               file <- @files,
               do:
                 Base.encode16(:crypto.hash(:sha256, "first " <> file), case: :lower) <>
                   "  " <> file
             )
  end

  test "a release that is not there yet is made, a pre-release for such a tag", ctx do
    assert {0, _,
            [
              "create v1.0.0 --verify-tag --latest=false --title techat v1.0.0 --generate-notes"
              | _
            ]} =
             attach(ctx, "v1.0.0")

    File.rm_rf!(ctx.release)

    for file <- File.ls!(Path.join(ctx.root, "dist")), file != @sums do
      dist = Path.join(ctx.root, "dist")
      new = String.replace(file, "v1.0.0", "v1.0.0-rc1")
      File.rename!(Path.join(dist, file), Path.join(dist, new))
    end

    assert {0, _, ["create v1.0.0-rc1 " <> rest | _]} = attach(ctx, "v1.0.0-rc1")

    assert rest ==
             "--verify-tag --latest=false --title techat v1.0.0-rc1 --generate-notes --prerelease"
  end

  test "nothing is attached without all four, without a tag or for a moved one", ctx do
    assert {1, _, []} = attach(ctx, "v1.0.0", %{"TAG_MOVED" => "yes"})
    assert {1, said, []} = attach(ctx, "v2.0.0")
    assert said =~ "should hold the four desktop files of v2.0.0, but holds: Techat-v1.0.0-"
    # The names of a dry run.
    assert {1, _, []} = attach(ctx, "")
    dist = Path.join(ctx.root, "dist")

    File.rename!(
      Path.join(dist, "Techat-v1.0.0-macOS-arm64-signed.dmg"),
      Path.join(dist, "Techat-v1.0.0-macOS-arm64.dmg")
    )

    assert {1, _, []} = attach(ctx, "v1.0.0")

    for file <- File.ls!(dist) do
      File.rename!(
        Path.join(dist, file),
        Path.join(dist, String.replace(file, "v1.0.0", "dryrun"))
      )
    end

    assert {0, said, []} = attach(ctx, "")
    assert said =~ "no tag, so nothing is attached"
    assert File.read!(Path.join(dist, @sums)) =~ "Techat-dryrun-macOS-arm64.dmg"
    File.rm!(Path.join(dist, "Techat-dryrun-Linux-amd64.deb"))
    assert {1, _, []} = attach(ctx, "")
    refute File.exists?(ctx.release)
  end

  test "when a file cannot be attached or comes back otherwise, none stays", ctx do
    File.mkdir!(ctx.release)
    File.write!(Path.join(ctx.release, "SHA256SUMS"), "the connector's")

    for env <- [
          %{"FAIL" => "upload " <> List.last(@files)},
          %{"FAIL" => "upload " <> @sums},
          %{"SPOIL" => hd(@files)},
          %{"SPOIL" => @sums}
        ] do
      assert {1, said, _} = attach(ctx, "v1.0.0", env)
      assert said =~ "so none of them is on it now. Run this job again."
      assert on_release(ctx) == ["SHA256SUMS"]
    end

    env = %{"SPOIL" => @sums, "FAIL2" => "delete " <> hd(@files)}
    assert {1, said, _} = attach(ctx, "v1.0.0", env)
    assert said =~ "these may still be on it: #{hd(@files)}. Run this job again."

    File.rm!(Path.join(ctx.release, hd(@files)))

    # While the list is there, the release counts as finished: nothing else goes.
    env = %{"SPOIL" => @sums, "FAIL2" => "delete " <> @sums}
    assert {1, said, asked} = attach(ctx, "v1.0.0", env)
    assert said =~ "so nothing else was removed. Do not use its desktop files. Delete #{@sums}"
    assert Enum.filter(asked, &(&1 =~ "delete")) == ["delete " <> @sums]
    assert on_release(ctx) == Enum.sort(["SHA256SUMS", @sums | @files])
    File.rm!(Path.join(ctx.release, @sums))

    # And that is what it takes.
    assert {0, _, _} = attach(ctx, "v1.0.0")
    assert on_release(ctx) == Enum.sort(["SHA256SUMS", @sums | @files])
  end

  test "cleanup after a failed view skips a list it never sent", ctx do
    File.mkdir!(ctx.release)
    env = %{"FAIL" => "upload " <> List.last(@files), "FAIL2" => "view"}
    assert {1, said, asked} = attach(ctx, "v1.0.0", env)
    refute said =~ "Delete #{@sums}"
    refute "delete #{@sums}" in asked
    assert on_release(ctx) == []
  end

  test "dots in the tag match only dots on the release", ctx do
    File.mkdir!(ctx.release)
    other = String.replace(hd(@files), "v1.0.0", "v1x0x0")
    path = Path.join(ctx.release, other)
    File.write!(path, "unrelated")

    assert {0, _, asked} = attach(ctx, "v1.0.0")
    assert asked == Enum.map(@files ++ [@sums], &"upload #{&1}")
    assert File.read!(path) == "unrelated"
  end

  test "what a killed run left is removed before the files are attached", ctx do
    File.mkdir!(ctx.release)
    left = Enum.take(@files, 2)
    leave = fn -> for f <- left, do: File.write!(Path.join(ctx.release, f), "cut off") end
    deleted = Enum.map(left, &"delete #{&1}")

    leave.()
    assert {0, _, asked} = attach(ctx, "v1.0.0")
    assert asked == deleted ++ Enum.map(@files ++ [@sums], &"upload #{&1}")
    assert File.read!(Path.join(ctx.release, hd(@files))) == "first " <> hd(@files)

    # The old one is gone and the new one does not arrive.
    File.rm!(Path.join(ctx.release, @sums))
    leave.()
    assert {1, said, _} = attach(ctx, "v1.0.0", %{"FAIL" => "upload " <> hd(@files)})
    assert said =~ "so none of them is on it now."
    assert on_release(ctx) == []

    # One that cannot be removed is not replaced either.
    leave.()
    assert {1, said, asked} = attach(ctx, "v1.0.0", %{"FAIL2" => hd(deleted)})
    assert said =~ "these may still be on it: #{hd(@files)}. Run this job again."
    refute Enum.any?(asked, &(&1 =~ "upload"))
  end

  test "a second run does not change a release that is finished", ctx do
    assert {0, _, _} = attach(ctx, "v1.0.0")
    file = hd(@files)
    File.write!(Path.join([ctx.root, "dist", file]), "second")

    assert {0, said, []} = attach(ctx, "v1.0.0")
    assert said =~ "Nothing was changed, and the files of this build were not used."
    assert File.read!(Path.join(ctx.release, file)) == "first " <> file
    # What the workflow keeps is the release's list, not one of this build.
    list = File.read!(Path.join(ctx.release, @sums))
    assert said =~ list
    assert File.read!(Path.join([ctx.root, "dist", @sums])) == list

    # A list without one of the four, with one twice, or with another file.
    [one | rest] = String.split(list, "\n", trim: true)

    for lines <- [rest, [one, one | rest], [one, one | tl(rest)], [one <> "x" | rest]] do
      File.write!(Path.join(ctx.release, @sums), Enum.map(lines, &(&1 <> "\n")))
      assert {1, said, []} = attach(ctx, "v1.0.0")
      assert said =~ "do not match it. Nothing was changed."
    end

    File.write!(Path.join(ctx.release, @sums), list)

    File.write!(Path.join(ctx.release, file), "something else")
    assert {1, said, []} = attach(ctx, "v1.0.0")
    assert said =~ "do not match it. Nothing was changed."
  end
end
