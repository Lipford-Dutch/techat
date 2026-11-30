defmodule Techat.RepoTest do
  # Changes TECHAT_DATA for a moment, so never async.
  use ExUnit.Case, async: false

  setup do
    dir = Path.join(System.tmp_dir!(), "techat-repo-test-#{System.unique_integer([:positive])}")
    previous = System.get_env("TECHAT_DATA")
    System.put_env("TECHAT_DATA", dir)

    on_exit(fn ->
      if previous,
        do: System.put_env("TECHAT_DATA", previous),
        else: System.delete_env("TECHAT_DATA")

      File.rm_rf!(dir)
    end)

    %{path: Path.join(dir, "techat.db")}
  end

  defp journal_mode(path) do
    {:ok, db} = Exqlite.Sqlite3.open(path)
    {:ok, stmt} = Exqlite.Sqlite3.prepare(db, "PRAGMA journal_mode")
    {:row, [mode]} = Exqlite.Sqlite3.step(db, stmt)
    Exqlite.Sqlite3.close(db)
    mode
  end

  test "starting on the empty file `mix ecto.create` leaves switches it to WAL first", %{
    path: path
  } do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, "")

    assert {:ok, config} = Techat.Repo.init(:supervisor, [])
    assert config[:database] == path
    assert journal_mode(path) == "wal"
  end

  test "only starting the repo touches the file, not reading its config", %{path: path} do
    assert {:ok, _} = Techat.Repo.init(:runtime, [])
    refute File.exists?(path)
  end
end
