defmodule Mix.Tasks.Techat.AgentTest do
  use Techat.DataCase

  import ExUnit.CaptureIO

  alias Mix.Tasks.Techat.Agent, as: Task
  alias Techat.Accounts.Agents

  setup do
    owner = owner_fixture(%{name: "Olive", email: "olive@example.com"})
    sam = member_fixture(%{name: "Sam", email: "sam@example.com"})
    %{owner: owner, sam: sam}
  end

  test "add prints the token and only the token" do
    output = capture_io(fn -> Task.run(~w(add --owner sam@example.com --name Claude)) end)

    assert output =~ ~r/\Atca_[A-Za-z0-9_-]{43}\n\z/

    assert {:ok, %{agent: %{name: "Claude", owner: %{name: "Sam"}}}} =
             Agents.authenticate(String.trim(output))
  end

  test "add refuses an unknown owner, a bad name or missing options, printing nothing" do
    assert_raise Mix.Error, ~r/No active person/, fn ->
      capture_io(fn -> Task.run(~w(add --owner nobody@example.com --name X)) end)
    end

    assert capture_io(fn ->
             assert_raise Mix.Error, ~r/not added/, fn ->
               Task.run(["add", "--owner", "sam@example.com", "--name", " "])
             end
           end) == ""

    assert_raise Mix.Error, ~r/Usage/, fn -> Task.run(~w(add --name X)) end
    assert_raise Mix.Error, ~r/Usage/, fn -> Task.run([]) end
  end

  test "list and revoke", %{sam: sam} do
    {agent, token} = agent_fixture(sam, %{name: "Claude"})

    assert capture_io(fn -> Task.run(["list"]) end) ==
             "#{agent.id}\tClaude\tsam@example.com\tactive\n"

    assert capture_io(fn -> Task.run(["revoke", Integer.to_string(agent.id)]) end) =~
             "Revoked Claude"

    assert Agents.authenticate(token) == :error
    assert capture_io(fn -> Task.run(["list"]) end) =~ "\trevoked\n"

    assert_raise Mix.Error, ~r/No agent/, fn ->
      capture_io(fn -> Task.run(["revoke", "999999"]) end)
    end
  end
end
