defmodule Techat.DataTest do
  use ExUnit.Case

  alias Techat.Data

  describe "resolve/2" do
    test "TECHAT_DATA wins over the default" do
      assert Data.resolve("/srv/techat", "/tmp/default") == "/srv/techat"
    end

    test "falls back to the default when TECHAT_DATA is unset or blank" do
      assert Data.resolve(nil, "/tmp/default") == "/tmp/default"
      assert Data.resolve("  ", "/tmp/default") == "/tmp/default"
    end

    test "returns an absolute path" do
      assert Data.resolve("relative/data", nil) == Path.expand("relative/data")
    end

    test "raises when neither is set, as in prod" do
      assert_raise RuntimeError, ~r/TECHAT_DATA is not set/, fn -> Data.resolve(nil, nil) end
    end
  end

  describe "dir!/0" do
    setup do
      previous = System.get_env("TECHAT_DATA")

      scratch =
        Path.join(System.tmp_dir!(), "techat-data-test-#{System.unique_integer([:positive])}")

      on_exit(fn ->
        File.rm_rf!(scratch)

        if previous,
          do: System.put_env("TECHAT_DATA", previous),
          else: System.delete_env("TECHAT_DATA")
      end)

      %{scratch: scratch}
    end

    test "creates the folder TECHAT_DATA names", %{scratch: scratch} do
      folder = Path.join(scratch, "nested/data")
      System.put_env("TECHAT_DATA", folder)

      assert Data.dir!() == folder
      assert File.dir?(folder)
      assert Data.database_path!() == Path.join(folder, "techat.db")
    end
  end

  test "the repo's database file is in the data folder and exists" do
    database = Techat.Repo.config()[:database]

    assert database == Data.database_path!()
    assert File.exists?(database)
  end
end
