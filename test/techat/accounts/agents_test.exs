defmodule Techat.Accounts.AgentsTest do
  use Techat.DataCase

  alias Techat.{Chat, Uploads}
  alias Techat.Accounts.{Agents, Member, MemberToken, Scope}

  defp scope(member), do: Scope.for_member(member)

  setup do
    owner = owner_fixture(%{name: "Olive Owner"})
    sam = member_fixture(%{name: "Sam"})
    lee = member_fixture(%{name: "Lee"})
    {:ok, general} = Chat.get_room(scope(sam), "general")
    %{owner: owner, sam: sam, lee: lee, general: general}
  end

  describe "adding an agent" do
    test "makes an agent member owned by the person, with a token shown once", %{sam: sam} do
      {:ok, agent, token} = Agents.add_agent(scope(sam), %{"name" => "Claude"})

      assert %Member{kind: "agent", name: "Claude", email: nil, hashed_password: nil} = agent
      assert agent.owner_id == sam.id
      assert agent.owner.name == "Sam"
      assert token =~ ~r/\Atca_[A-Za-z0-9_-]{43}\z/
      assert {:ok, %{agent: %{id: id}}} = Agents.authenticate(token)
      assert id == agent.id
    end

    test "joins no room by default", %{sam: sam} do
      {agent, _token} = agent_fixture(sam)
      assert Chat.list_my_rooms(scope(agent)) == []
    end

    test "names follow the member name rule", %{sam: sam} do
      assert {:error, changeset} = Agents.add_agent(scope(sam), %{"name" => " "})
      assert "Enter a name." in errors_on(changeset).name

      assert {:error, changeset} = Agents.add_agent(scope(sam), %{"name" => "a\u202Eb"})
      assert "Remove the invisible direction marks." in errors_on(changeset).name

      assert {:error, _} = Agents.add_agent(scope(sam), %{"name" => String.duplicate("x", 81)})
    end

    test "a person adds agents and makes tokens at most 20 times a minute", %{sam: sam} do
      {agent, _} = agent_fixture(sam)
      for _ <- 1..19, do: assert({:ok, _} = Agents.new_token(scope(sam), agent.id))
      assert {:error, :too_fast} = Agents.new_token(scope(sam), agent.id)
      assert {:error, :too_fast} = Agents.add_agent(scope(sam), %{"name" => "One more"})
    end

    test "an agent cannot add agents", %{sam: sam} do
      {agent, _} = agent_fixture(sam)
      assert {:error, :not_found} = Agents.add_agent(scope(agent), %{"name" => "Sub"})
    end
  end

  describe "tokens" do
    test "are stored only as a SHA-256 hash", %{sam: sam} do
      {agent, token} = agent_fixture(sam)
      "tca_" <> encoded = token
      bytes = Base.url_decode64!(encoded, padding: false)

      rows = Repo.all(from(t in MemberToken, where: t.member_id == ^agent.id))
      assert [%{context: "agent", token: stored}] = rows
      assert stored == :crypto.hash(:sha256, bytes)
      refute stored == bytes

      # Nowhere in any text column of the database either.
      for table <- ~w(members members_tokens messages) do
        %{rows: rows} = Repo.query!("SELECT * FROM #{table}")
        refute inspect(rows) =~ encoded
      end
    end

    test "a wrong, malformed or missing token is refused", %{sam: sam} do
      {_agent, token} = agent_fixture(sam)

      for bad <- [
            nil,
            "",
            "tca_",
            String.replace(token, "tca_", "tcb_"),
            token <> "x",
            "tca_" <> String.duplicate("A", 43),
            "tca_" <> String.duplicate("!", 43),
            String.duplicate("a", 10_000),
            123
          ] do
        assert Agents.authenticate(bad) == :error
      end
    end

    test "a new token ends the old one", %{sam: sam} do
      {agent, old} = agent_fixture(sam)
      {:ok, new} = Agents.new_token(scope(sam), agent.id)

      assert Agents.authenticate(old) == :error
      assert {:ok, _} = Agents.authenticate(new)
    end

    test "revoking ends the token at once and deactivates the agent", %{sam: sam, general: g} do
      {agent, token} = agent_fixture(sam, rooms: [g])
      message = message_fixture(agent, g, "Still here")

      {:ok, revoked} = Agents.revoke_agent(scope(sam), agent.id)
      refute Member.active?(revoked)
      assert Agents.authenticate(token) == :error
      assert Repo.all(from(t in MemberToken, where: t.member_id == ^agent.id)) == []
      # Its messages stay.
      assert {:ok, %{body: "Still here"}} = Chat.get_message(scope(sam), message.id)
    end

    test "an agent whose owner is deactivated is refused", %{owner: owner, sam: sam} do
      {_agent, token} = agent_fixture(sam)
      {:ok, _} = Techat.Accounts.Admin.deactivate_member(scope(owner), sam.id)
      assert Agents.authenticate(token) == :error
    end

    test "marks the last use at most once a minute", %{sam: sam} do
      {agent, token} = agent_fixture(sam)
      used = fn -> Repo.one(from(t in MemberToken, where: t.member_id == ^agent.id)).used_at end

      assert used.() == nil
      {:ok, _} = Agents.authenticate(token)
      first = used.()
      assert first

      old = DateTime.add(first, -30, :second)

      Repo.update_all(from(t in MemberToken, where: t.member_id == ^agent.id),
        set: [used_at: old]
      )

      {:ok, _} = Agents.authenticate(token)
      assert used.() == old

      older = DateTime.add(first, -61, :second)

      Repo.update_all(from(t in MemberToken, where: t.member_id == ^agent.id),
        set: [used_at: older]
      )

      {:ok, _} = Agents.authenticate(token)
      assert DateTime.compare(used.(), older) == :gt
    end
  end

  describe "who manages an agent" do
    test "a person cannot rename, re-token, revoke or move someone else's agent",
         %{sam: sam, lee: lee, general: g} do
      {agent, token} = agent_fixture(sam)

      assert {:error, :not_found} = Agents.rename_agent(scope(lee), agent.id, %{"name" => "X"})
      assert {:error, :not_found} = Agents.new_token(scope(lee), agent.id)
      assert {:error, :not_found} = Agents.revoke_agent(scope(lee), agent.id)
      assert {:error, :not_found} = Agents.add_to_room(scope(lee), agent.id, g.id)
      assert {:error, :not_found} = Agents.get_agent(scope(lee), agent.id)
      assert Agents.list_agents(scope(lee)) == []
      assert Agents.list_other_agents(scope(lee)) == []
      assert {:ok, _} = Agents.authenticate(token)
    end

    test "the install's owner can revoke anyone's agent and take it out of rooms they read, but add it nowhere",
         %{owner: owner, sam: sam, general: g} do
      {agent, token} = agent_fixture(sam)
      assert [%{id: id}] = Agents.list_other_agents(scope(owner))
      assert id == agent.id

      assert {:error, :not_found} = Agents.add_to_room(scope(owner), agent.id, g.id)
      {:ok, _} = Agents.add_to_room(scope(sam), agent.id, g.id)
      assert {:ok, _} = Agents.remove_from_room(scope(owner), agent.id, g.id)
      assert {:error, :not_found} = Agents.rename_agent(scope(owner), agent.id, %{"name" => "X"})
      assert {:ok, _} = Agents.revoke_agent(scope(owner), agent.id)
      assert Agents.authenticate(token) == :error
    end

    test "an owner cannot add their agent to a room they are not in",
         %{owner: owner, sam: sam} do
      open = room_fixture(owner, %{name: "Ops", kind: "open"})
      private = room_fixture(owner, %{name: "Secret", kind: "private"})
      {agent, _} = agent_fixture(sam)

      assert {:error, :not_joined} = Agents.add_to_room(scope(sam), agent.id, open.id)
      assert {:error, :not_found} = Agents.add_to_room(scope(sam), agent.id, private.id)
      assert {:error, :not_found} = Chat.get_room(scope(agent), open.slug)

      {:ok, _} = Chat.join_room(scope(sam), open.id)
      assert {:ok, _} = Agents.add_to_room(scope(sam), agent.id, open.id)
      assert {:ok, _} = Chat.get_room(scope(agent), open.slug)
    end

    test "never to a direct message or an archived room", %{owner: owner, sam: sam} do
      {:ok, dm} = Chat.start_direct(scope(sam), [owner.id])
      archived = room_fixture(sam, %{name: "Old"})
      {:ok, _} = Chat.archive_room(scope(sam), archived.id)
      {agent, _} = agent_fixture(sam)

      assert {:error, :not_found} = Agents.add_to_room(scope(sam), agent.id, dm.id)
      assert {:error, :archived} = Agents.add_to_room(scope(sam), agent.id, archived.id)
    end

    test "removing takes the agent out", %{sam: sam, general: g} do
      {agent, _} = agent_fixture(sam, rooms: [g])
      assert [%{id: id}] = Agents.list_agent_rooms(scope(sam), agent)
      assert id == g.id

      {:ok, _} = Agents.remove_from_room(scope(sam), agent.id, g.id)
      assert {:error, :not_found} = Chat.get_room(scope(agent), "general")
    end

    test "an owner who leaves a room takes their agents out of it", %{sam: sam} do
      room = room_fixture(sam, %{name: "Mine", kind: "open"})
      {agent, _} = agent_fixture(sam, rooms: [room])
      {:ok, _} = Chat.leave_room(scope(sam), room.id)
      assert {:error, :not_found} = Chat.get_room(scope(agent), room.slug)
    end

    test "agents do not count as members left in a private room", %{sam: sam} do
      room = room_fixture(sam, %{name: "Solo", kind: "private"})
      {_agent, _} = agent_fixture(sam, rooms: [room])
      assert {:error, :last_member} = Chat.leave_room(scope(sam), room.id)
    end

    test "the owner sets and removes the agent's photo; nobody else can",
         %{sam: sam, lee: lee} do
      {agent, _} = agent_fixture(sam)
      file = temp_file(png(), "face.png")

      assert {:error, :not_found} = Uploads.set_photo(scope(lee), agent.id, file)
      assert {:error, :not_found} = Uploads.set_photo(scope(agent), agent.id, file)
      assert {:ok, %{photo_id: photo_id}} = Uploads.set_photo(scope(sam), agent.id, file)
      assert photo_id
      assert {:ok, %{photo_id: nil}} = Uploads.remove_photo(scope(sam), agent.id)
    end
  end

  describe "what an agent may not do" do
    test "create, rename or archive rooms, join, add members, start a direct message",
         %{owner: owner, sam: sam, lee: lee, general: g} do
      private = room_fixture(sam, %{name: "Team", kind: "private"})
      open = room_fixture(sam, %{name: "Open one", kind: "open"})
      {agent, _} = agent_fixture(sam, rooms: [g, private])
      a = scope(agent)

      assert {:error, :not_found} = Chat.create_room(a, %{"name" => "Mine", "kind" => "open"})
      refute Chat.can_manage?(a, g)
      assert {:error, :not_found} = Chat.join_room(a, open.id)
      assert {:error, :not_found} = Chat.add_member(a, private.id, lee.id)
      assert {:error, :not_found} = Chat.start_direct(a, [sam.id])
      assert {:error, :not_found} = Chat.leave_room(a, g.id)
      assert Chat.list_direct_choices(a) == []

      # Nor can a person start a direct message with an agent.
      assert {:error, :no_member} = Chat.start_direct(scope(owner), [agent.id])
      refute Enum.any?(Chat.list_direct_choices(scope(sam)), &(&1.id == agent.id))
    end
  end

  test "tokens track independent use and the latest use wins regardless of id", %{sam: sam} do
    {agent, first} = agent_fixture(sam)
    s = scope(sam)
    {:ok, second} = Agents.add_token(s, agent.id, " air ")

    assert {:ok, [%{name: "primary", last_used_at: nil}, %{name: "air", last_used_at: nil}]} =
             Agents.list_tokens(s, agent.id)

    assert {:ok, %{token_id: id}} = Agents.authenticate(second)

    assert {:ok, [%{last_used_at: nil}, %{id: ^id, last_used_at: %DateTime{}}]} =
             Agents.list_tokens(s, agent.id)

    earlier = DateTime.add(DateTime.utc_now(:second), -120)
    Repo.update_all(from(t in MemberToken, where: t.id == ^id), set: [used_at: earlier])
    assert {:ok, _} = Agents.authenticate(first)

    assert {:ok, [%{last_used_at: latest}, %{last_used_at: ^earlier}]} =
             Agents.list_tokens(s, agent.id)

    assert DateTime.after?(latest, earlier)
    assert Agents.last_active([agent.id])[agent.id] == latest
    assert {:ok, _} = Agents.new_token(s, agent.id)
    assert :error = Agents.authenticate(first)
    assert {:ok, %{token_id: ^id}} = Agents.authenticate(second)
    assert :ok = Agents.revoke_token(s, agent.id, id)
    assert :error = Agents.authenticate(second)
    assert {:ok, [%{name: "primary"}]} = Agents.list_tokens(s, agent.id)
  end

  test "names are unique per agent and only the owner can manage tokens", %{
    sam: sam,
    owner: owner,
    lee: lee
  } do
    {agent, first} = agent_fixture(sam)
    {other, _} = agent_fixture(sam)
    s = scope(sam)
    {:ok, second} = Agents.add_token(s, agent.id, "air")
    {:ok, %{token_id: id}} = Agents.authenticate(second)
    assert {:error, :name_taken} = Agents.add_token(s, agent.id, " air ")
    assert {:ok, _} = Agents.add_token(s, other.id, "air")

    for name <- [nil, " ", "a\tb", String.duplicate("a", 65)] do
      assert {:error, :invalid_name} = Agents.add_token(s, agent.id, name)
    end

    for outsider <- [owner, lee, agent] do
      assert {:error, :not_found} = Agents.add_token(scope(outsider), agent.id, "extra")
      assert {:error, :not_found} = Agents.list_tokens(scope(outsider), agent.id)
      assert {:error, :not_found} = Agents.revoke_token(scope(outsider), agent.id, id)
    end

    assert {:error, :not_found} = Agents.revoke_token(s, other.id, id)
    assert {:ok, _} = Agents.authenticate(second)
    assert {:ok, _} = Agents.revoke_agent(s, agent.id)
    assert :error = Agents.authenticate(first)
    assert :error = Agents.authenticate(second)
  end
end
