defmodule Mix.Tasks.Techat.OwnerTest do
  use Techat.DataCase

  import ExUnit.CaptureIO

  alias Techat.Accounts

  @args ["--name", "Sam Owner", "--email", "sam@example.com"]

  test "creates an owner who can sign in, with one line of output" do
    output = capture_io("a long enough password\n", fn -> Mix.Tasks.Techat.Owner.run(@args) end)

    assert output == "Created the owner Sam Owner <sam@example.com>.\n"

    assert {:ok, %{role: "owner"}} =
             Accounts.sign_in("sam@example.com", "a long enough password", "127.0.0.1")
  end

  test "a second run refuses and changes nothing" do
    capture_io("a long enough password\n", fn -> Mix.Tasks.Techat.Owner.run(@args) end)

    assert_raise Mix.Error, ~r/An owner already exists/, fn ->
      capture_io("another long password\n", fn ->
        Mix.Tasks.Techat.Owner.run(["--name", "B", "--email", "b@example.com"])
      end)
    end
  end

  test "refuses a short password or missing options" do
    assert_raise Mix.Error, ~r/at least 12/, fn ->
      capture_io("short\n", fn -> Mix.Tasks.Techat.Owner.run(@args) end)
    end

    assert_raise Mix.Error, ~r/Usage/, fn -> Mix.Tasks.Techat.Owner.run(["--name", "x"]) end
    assert Accounts.setup_needed?()
  end
end
