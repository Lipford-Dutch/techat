defmodule Techat.FolderNamesTest do
  @moduledoc "A data folder whose name has brackets or braces works like any other."
  use ExUnit.Case, async: false

  alias Techat.{Backup, Data}
  alias Techat.Backup.Archive
  alias Techat.Uploads.Storage

  @name "ab/cd/" <> String.duplicate("ab", 16)

  for folder <- ["plain", "a[b]c", "q{x,y}"] do
    describe "a data folder named #{folder}" do
      setup do
        root = Path.join(System.tmp_dir!(), "techat-names-#{System.unique_integer([:positive])}")
        before = System.get_env("TECHAT_DATA")
        System.put_env("TECHAT_DATA", Path.join(root, unquote(folder)))

        on_exit(fn ->
          if before,
            do: System.put_env("TECHAT_DATA", before),
            else: System.delete_env("TECHAT_DATA")

          File.rm_rf!(root)
        end)

        %{root: root, dir: Data.dir!()}
      end

      test "is searched for its files", %{dir: dir} do
        file(dir, "one/a")
        file(dir, "one/.b")
        file(dir, "two/c")

        assert Enum.sort(Data.find(dir, "*/*")) ==
                 for(f <- ~w(one/.b one/a two/c), do: join(dir, f))

        assert length(Data.find(dir, "**")) == 5
        assert Data.find(join(dir, "none"), "*") == []
      end

      test "is restored into with --force only, once it holds uploads", ctx do
        from = join(ctx.root, "from")
        File.mkdir_p!(from)
        {:ok, _, _} = Backup.Database.migrate(join(from, "techat.db"))
        archive = join(ctx.root, "backup.tar.gz")
        {:ok, _} = Backup.create(from, archive)
        upload = file(ctx.dir, "uploads/" <> @name)

        assert {:error, reason} = Backup.restore(archive, ctx.dir)
        assert reason =~ "already holds data; pass --force"
        assert File.exists?(upload)

        assert {:ok, %{kept: kept}} = Backup.restore(archive, ctx.dir, force: true)
        assert File.exists?(Path.join([kept, "uploads", @name]))
      end

      test "takes an unpacked archive of the size it was given", ctx do
        archive = join(ctx.root, "some.tar.gz")
        entry = {~c"uploads/x", :binary.copy("x", 10_000)}
        :ok = :erl_tar.create(to_charlist(archive), [entry], [:compressed])

        assert Archive.unpack(archive, ctx.dir, 10_000) == :ok
        assert {:error, _} = Archive.unpack(archive, ctx.dir, 9_999)
      end

      test "keeps an upload as long as it is still written to", ctx do
        file(ctx.dir, "tmp/api-1/part")
        folder = join(ctx.dir, "tmp/api-1")
        now = System.os_time(:second)
        File.touch!(folder, now - 7_200)
        assert Storage.list_pending_older_than(now - 3_600) == []

        File.touch!(join(folder, "part"), now - 7_200)
        File.touch!(folder, now - 7_200)
        assert Storage.list_pending_older_than(now - 3_600) == [folder]
      end

      test "is swept of old files nothing refers to", ctx do
        stored = file(ctx.dir, "uploads/" <> @name)
        other = file(ctx.dir, "uploads/ab/cd/left.tmp")
        now = System.os_time(:second)
        assert Storage.list_older_than(now - 3_600) == []

        for path <- [stored, other], do: File.touch!(path, now - 7_200)

        assert Enum.sort(Storage.list_older_than(now - 3_600)) ==
                 [{:other, other}, {:stored, @name}]
      end
    end
  end

  defp join(dir, name), do: Path.join(dir, name)

  defp file(dir, name) do
    path = Path.join(dir, name)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, "x")
    path
  end
end
