defmodule Techat.GuardsTest do
  @moduledoc """
  Guards tested where they live, so that deleting one fails a test even when
  every path into it also refuses for another reason: an agent never reads
  a direct message (`Techat.Chat.Access.readable_rooms/1`), and a connector
  token works only while its person is active
  (`Techat.Work.Connectors.authenticate/1`). Each test makes the state the
  guard alone refuses, writing rows directly where the context would never
  make them.
  """
  use Techat.DataCase

  alias Techat.Accounts.{Member, Scope}
  alias Techat.Chat
  alias Techat.Chat.{Access, Membership, Room}
  alias Techat.Work.Connectors

  defp scope(member), do: Scope.for_member(member)

  test "an agent with a membership row in a direct message still cannot read it" do
    owner = owner_fixture(%{name: "Olive"})
    sam = member_fixture(%{name: "Sam"})
    {:ok, direct} = Chat.start_direct(scope(sam), [owner.id])
    {agent, _} = agent_fixture(sam)

    # The context never lets an agent into a direct message; make the row
    # by hand, so only the `kind != "direct"` clause stands in the way.
    Repo.insert!(%Membership{room_id: direct.id, member_id: agent.id})
    agent = Repo.preload(agent, :owner)

    readable = Repo.all(from(r in Access.readable_rooms(scope(agent)), select: r.id))
    refute direct.id in readable
    assert Access.check_read(scope(agent), direct) == {:error, :not_found}

    # The row is real: a private room with the same kind of row is readable.
    private = room_fixture(sam, %{name: "Private", kind: "private"})
    Repo.insert!(%Membership{room_id: private.id, member_id: agent.id})
    assert private.id in Repo.all(from(r in Access.readable_rooms(scope(agent)), select: r.id))
    assert %Room{kind: "direct"} = Repo.get!(Room, direct.id)
  end

  test "a connector token stops working the moment its person is deactivated" do
    sam = member_fixture(%{name: "Sam"})
    {_connector, token} = connector_fixture(sam)
    assert {:ok, _} = Connectors.authenticate(token)

    # Deactivate by hand, leaving the connector row in place, so only the
    # active check refuses it.
    Repo.update_all(from(m in Member, where: m.id == ^sam.id),
      set: [deactivated_at: DateTime.utc_now(:second)]
    )

    assert Connectors.authenticate(token) == :error
  end
end
