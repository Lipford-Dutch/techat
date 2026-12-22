defmodule Mix.Tasks.Techat.ConnectorTest do
  use Techat.DataCase

  import ExUnit.CaptureIO

  alias Mix.Tasks.Techat.Connector, as: Task
  alias Techat.Work.Connectors

  setup do
    %{sam: member_fixture(%{name: "Sam", email: "sam@example.com"})}
  end

  test "add prints the token and only the token; list and revoke", %{sam: sam} do
    output = capture_io(fn -> Task.run(~w(add --owner sam@example.com --name laptop)) end)
    assert output =~ ~r/\Atcc_[A-Za-z0-9_-]+\n\z/
    assert {:ok, connector} = Connectors.authenticate(String.trim(output))
    assert connector.member_id == sam.id

    assert capture_io(fn -> Task.run(~w(list --owner sam@example.com)) end) =~
             ~r/\A#{connector.id}\tlaptop\t/

    assert capture_io(fn -> Task.run(~w(revoke #{connector.id} --owner sam@example.com)) end) ==
             "Connector revoked.\n"

    assert Connectors.authenticate(String.trim(output)) == :error
  end

  test "add refuses an unknown person or missing options, printing nothing" do
    assert capture_io(fn ->
             assert_raise Mix.Error, ~r/No active person/, fn ->
               Task.run(~w(add --owner nobody@example.com --name laptop))
             end
           end) == ""

    assert_raise Mix.Error, ~r/Usage/, fn -> Task.run(~w(add --name laptop)) end
  end
end
