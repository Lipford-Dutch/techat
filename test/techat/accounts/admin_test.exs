defmodule Techat.Accounts.AdminTest do
  use Techat.DataCase

  alias Techat.Accounts
  alias Techat.Accounts.{Admin, Agents, Member, PersonalTokens, Scope}

  setup do
    owner = owner_fixture()
    %{owner: owner, scope: Scope.for_member(owner)}
  end

  test "a member who is not the owner gets not_found for everything", %{owner: owner} do
    member = member_fixture()
    scope = Scope.for_member(member)

    assert {:error, :not_found} = Admin.list_members(scope)
    assert {:error, :not_found} = Admin.deactivate_member(scope, owner.id)
    assert {:error, :not_found} = Admin.reactivate_member(scope, owner.id)
    assert {:error, :not_found} = Admin.create_reset_token(scope, owner.id)
    assert {:error, :not_found} = Admin.list_members(nil)
  end

  test "lists members a page at a time", %{scope: scope} do
    for _ <- 1..Admin.page_size(), do: member_fixture()

    assert {:ok, first, true} = Admin.list_members(scope, 1)
    assert length(first) == Admin.page_size()
    assert {:ok, [_], false} = Admin.list_members(scope, 2)
  end

  test "deactivating keeps the record, ends sessions and can be undone", %{scope: scope} do
    member = member_fixture()
    token = Accounts.generate_session_token(member)
    Phoenix.PubSub.subscribe(Techat.PubSub, Accounts.session_topic(token))

    assert {:ok, %Member{deactivated_at: %DateTime{}}} = Admin.deactivate_member(scope, member.id)
    assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}
    assert session_tokens(member) == []
    assert Repo.get(Member, member.id)

    assert {:ok, %Member{deactivated_at: nil}} = Admin.reactivate_member(scope, "#{member.id}")
    assert {:ok, _} = Accounts.sign_in(member.email, valid_member_password(), "127.0.0.1")
  end

  test "the owner cannot deactivate themselves", %{owner: owner, scope: scope} do
    assert {:error, :self} = Admin.deactivate_member(scope, owner.id)
  end

  test "of two owners deactivating each other at once, one stays active", %{owner: owner} do
    second = owner_fixture()

    results =
      [{owner, second}, {second, owner}]
      |> Enum.map(fn {actor, target} ->
        Task.async(fn -> Admin.deactivate_member(Scope.for_member(actor), target.id) end)
      end)
      |> Enum.map(&Task.await/1)

    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    active = Repo.all(from(m in Member, where: m.role == "owner" and is_nil(m.deactivated_at)))
    assert length(active) == 1
  end

  test "a deactivated owner can do nothing", %{owner: owner, scope: scope} do
    second = owner_fixture()
    assert {:ok, _} = Admin.deactivate_member(Scope.for_member(second), owner.id)
    assert {:error, :not_found} = Admin.deactivate_member(scope, second.id)
    assert {:error, :not_found} = Admin.list_members(scope)
  end

  test "a reset link made before a deactivation does not work after reactivation",
       %{scope: scope} do
    member = member_fixture()
    {:ok, token} = Admin.create_reset_token(scope, member.id)

    {:ok, _} = Admin.deactivate_member(scope, member.id)
    {:ok, _} = Admin.reactivate_member(scope, member.id)

    assert Accounts.get_member_by_reset_token(token) == nil

    assert {:error, :invalid_link} =
             Accounts.reset_password(token, %{"password" => "a brand new password"})
  end

  test "a reset link replaces earlier ones for that member", %{scope: scope} do
    member = member_fixture()
    {:ok, first} = Admin.create_reset_token(scope, member.id)
    {:ok, second} = Admin.create_reset_token(scope, member.id)

    assert Accounts.get_member_by_reset_token(first) == nil
    assert Accounts.get_member_by_reset_token(second).id == member.id
  end

  test "ids that are not numbers are not found", %{scope: scope} do
    for bad <- ["x", "", nil, "1; DROP TABLE members", "99999999999999999999999", -3] do
      assert {:error, :not_found} = Admin.deactivate_member(scope, bad)
    end
  end

  describe "owners" do
    test "an owner makes an active member an owner, who can then act as one", %{scope: scope} do
      member = member_fixture()
      refute Admin.owner?(Scope.for_member(member))

      assert {:ok, %Member{role: "owner"}} = Admin.make_owner(scope, "#{member.id}")
      assert Admin.owner?(Scope.for_member(member))
      assert {:ok, _, _} = Admin.list_members(Scope.for_member(member))
      # Again is fine.
      assert {:ok, %Member{role: "owner"}} = Admin.make_owner(scope, member.id)
    end

    test "a deactivated member is not made an owner", %{scope: scope} do
      member = member_fixture()
      {:ok, _} = Admin.deactivate_member(scope, member.id)

      assert {:error, :deactivated} = Admin.make_owner(scope, member.id)
      assert Repo.get!(Member, member.id).role == "member"
    end

    test "a member who is not an owner can neither make nor remove owners", %{owner: owner} do
      member = member_fixture()
      other = member_fixture()
      scope = Scope.for_member(member)

      assert {:error, :not_found} = Admin.make_owner(scope, member.id)
      assert {:error, :not_found} = Admin.make_owner(scope, other.id)
      assert {:error, :not_found} = Admin.remove_owner(scope, owner.id)
      assert {:error, :not_found} = Admin.make_owner(nil, member.id)
      assert Repo.get!(Member, member.id).role == "member"
      assert Repo.get!(Member, owner.id).role == "owner"
    end

    test "an agent is never made an owner", %{owner: owner, scope: scope} do
      {agent, _token} = agent_fixture(owner)
      assert {:error, :not_found} = Admin.make_owner(scope, agent.id)
    end

    test "an owner takes the role from another owner, and from themself", %{
      owner: owner,
      scope: scope
    } do
      second = owner_fixture()
      third = owner_fixture()

      assert {:ok, %Member{role: "member"}} = Admin.remove_owner(scope, second.id)
      refute Admin.owner?(Scope.for_member(second))

      assert {:ok, %Member{role: "member"}} = Admin.remove_owner(scope, owner.id)
      refute Admin.owner?(scope)
      assert Admin.owner?(Scope.for_member(third))
      # Already a member is fine.
      assert {:ok, %Member{role: "member"}} =
               Admin.remove_owner(Scope.for_member(third), second.id)
    end

    test "the last active owner keeps the role", %{owner: owner, scope: scope} do
      assert {:error, :last_owner} = Admin.remove_owner(scope, owner.id)
      assert Repo.get!(Member, owner.id).role == "owner"

      # A deactivated second owner does not count as one.
      second = owner_fixture()
      {:ok, _} = Admin.deactivate_member(scope, second.id)
      assert {:error, :last_owner} = Admin.remove_owner(scope, owner.id)
      # But the deactivated one can lose the role.
      assert {:ok, %Member{role: "member"}} = Admin.remove_owner(scope, second.id)
    end

    test "of two owners taking the role from each other at once, one stays an owner",
         %{owner: owner} do
      for _round <- 1..10 do
        second = owner_fixture()

        results =
          [{owner, second}, {second, owner}]
          |> Enum.map(fn {actor, target} ->
            Task.async(fn -> Admin.remove_owner(Scope.for_member(actor), target.id) end)
          end)
          |> Enum.map(&Task.await/1)

        assert Enum.count(results, &match?({:ok, _}, &1)) == 1
        assert [_] = active_owners()

        # Put the survivor back as `owner` and the other as a member for the next round.
        [survivor] = active_owners()

        Repo.update_all(from(m in Member, where: m.id in ^[owner.id, second.id]),
          set: [role: "member"]
        )

        Repo.update_all(from(m in Member, where: m.id == ^owner.id), set: [role: "owner"])
        assert survivor.id in [owner.id, second.id]
      end
    end

    test "of three owners each taking the role from the next at once, one stays", %{
      owner: owner
    } do
      second = owner_fixture()
      third = owner_fixture()

      [{owner, second}, {second, third}, {third, owner}]
      |> Enum.map(fn {actor, target} ->
        Task.async(fn -> Admin.remove_owner(Scope.for_member(actor), target.id) end)
      end)
      |> Enum.each(&Task.await/1)

      assert [_ | _] = active_owners()
    end

    test "a deactivation and a demotion at once never leave no owner", %{owner: owner} do
      second = owner_fixture()

      [
        Task.async(fn -> Admin.deactivate_member(Scope.for_member(owner), second.id) end),
        Task.async(fn -> Admin.remove_owner(Scope.for_member(second), owner.id) end)
      ]
      |> Enum.each(&Task.await/1)

      assert [_] = active_owners()
    end

    test "a demoted owner's personal access tokens lose admin, and do not get it back",
         %{scope: scope} do
      second = owner_fixture()
      {_record, token} = pat_fixture(second, ["read", "admin"])
      assert {:ok, %Scope{token_scopes: ["read", "admin"]}} = PersonalTokens.authenticate(token)

      {:ok, _} = Admin.remove_owner(scope, second.id)
      assert {:ok, %Scope{token_scopes: ["read"]}} = PersonalTokens.authenticate(token)

      {:ok, _} = Admin.make_owner(scope, second.id)
      assert {:ok, %Scope{token_scopes: ["read"]}} = PersonalTokens.authenticate(token)
    end

    test "a demoted owner's pages are told at once", %{scope: scope} do
      second = owner_fixture()
      Phoenix.PubSub.subscribe(Techat.PubSub, Admin.access_topic(second.id))

      {:ok, _} = Admin.remove_owner(scope, second.id)
      assert_receive :access_changed

      # Nothing is said when nothing changed.
      {:ok, _} = Admin.remove_owner(scope, second.id)
      refute_receive :access_changed

      for change <- [&Admin.make_owner/2, &Admin.deactivate_member/2, &Admin.reactivate_member/2] do
        {:ok, _} = change.(scope, second.id)
        assert_receive :access_changed
      end
    end

    test "a token that had only admin is revoked on demotion", %{scope: scope} do
      second = owner_fixture()
      {_record, admin_only} = pat_fixture(second, ["admin"], "Admin only")
      {_record, mixed} = pat_fixture(second, ["read", "admin"], "Mixed")

      {:ok, _} = Admin.remove_owner(scope, second.id)

      assert :error = PersonalTokens.authenticate(admin_only)
      assert {:ok, %Scope{token_scopes: ["read"]}} = PersonalTokens.authenticate(mixed)

      assert [%{name: "Mixed", scopes: ["read"]}] =
               PersonalTokens.list_tokens(Scope.for_member(second))
    end

    test "an owner acting through a personal access token can do nothing here", %{
      owner: owner
    } do
      member = member_fixture()
      {_record, token} = pat_fixture(owner, ["read", "write", "admin"])
      {:ok, token_scope} = PersonalTokens.authenticate(token)
      assert Admin.owner?(token_scope)

      assert {:error, :not_found} = Admin.list_members(token_scope)
      assert {:error, :not_found} = Admin.make_owner(token_scope, member.id)
      assert {:error, :not_found} = Admin.remove_owner(token_scope, owner.id)
      assert {:error, :not_found} = Admin.deactivate_member(token_scope, member.id)
      assert {:error, :not_found} = Admin.reactivate_member(token_scope, member.id)
      assert {:error, :not_found} = Admin.create_reset_token(token_scope, member.id)
      assert {:error, :not_found} = Techat.Accounts.Invites.create_invite(token_scope)
      assert Repo.get!(Member, member.id).role == "member"
    end

    test "the operator at the terminal needs no owner", %{owner: owner} do
      member = member_fixture()

      assert {:ok, %Member{role: "owner"}} = Admin.make_owner(:operator, member.id)
      assert {:ok, %Member{role: "member"}} = Admin.remove_owner(:operator, owner.id)
      assert {:error, :last_owner} = Admin.remove_owner(:operator, member.id)
      assert {:error, :last_owner} = Admin.deactivate_member(:operator, member.id)
      assert {:ok, token} = Admin.create_reset_token(:operator, member.id)
      assert Accounts.get_member_by_reset_token(token).id == member.id
    end
  end

  describe "deactivating revokes what a person could do by machine" do
    test "personal access tokens and connectors are revoked and stay revoked", %{scope: scope} do
      member = member_fixture()
      {_record, pat} = pat_fixture(member)
      {_connector, connector_token} = connector_fixture(member)
      {agent, agent_token} = agent_fixture(member)

      assert {:ok, _} = PersonalTokens.authenticate(pat)
      assert {:ok, _} = Techat.Work.Connectors.authenticate(connector_token)
      assert {:ok, _} = Agents.authenticate(agent_token)

      {:ok, _} = Admin.deactivate_member(scope, member.id)

      assert :error = PersonalTokens.authenticate(pat)
      assert :error = Techat.Work.Connectors.authenticate(connector_token)
      assert :error = Agents.authenticate(agent_token)
      assert PersonalTokens.list_tokens(Scope.for_member(member)) == []

      {:ok, _} = Admin.reactivate_member(scope, member.id)

      # Personal tokens and connectors are made again; agents work again.
      assert :error = PersonalTokens.authenticate(pat)
      assert :error = Techat.Work.Connectors.authenticate(connector_token)
      assert {:ok, %{agent: %{id: id}}} = Agents.authenticate(agent_token)
      assert id == agent.id
      assert Techat.Work.Connectors.list_connectors(Scope.for_member(member)) == []
    end

    test "a refused deactivation revokes nothing", %{owner: owner} do
      second = owner_fixture()
      {_record, pat} = pat_fixture(owner)
      assert {:ok, _} = Admin.remove_owner(Scope.for_member(second), second.id)

      assert {:error, :last_owner} = Admin.deactivate_member(:operator, owner.id)
      assert {:ok, _} = PersonalTokens.authenticate(pat)
    end
  end

  describe "room alert endpoints pass on with the owner role" do
    setup %{owner: owner} do
      room = room_fixture(owner, %{"name" => "ops"})

      {:ok, hook, %{token: token}} =
        Techat.RoomAlerts.add_hook(Scope.for_member(owner), %{
          "name" => "onq alerts",
          "room_id" => "#{room.id}"
        })

      %{room: room, hook: hook, hook_token: token}
    end

    test "to the owner who took the role, when they are in the room", %{
      owner: owner,
      room: room,
      hook: hook
    } do
      second = owner_fixture(%{name: "Pat Second"})
      :ok = Techat.Chat.Memberships.insert_membership(room.id, second.id)

      {:ok, _} = Admin.remove_owner(Scope.for_member(second), owner.id)

      assert Repo.get!(Member, hook.agent_id).owner_id == second.id
      assert Repo.get!(Techat.RoomAlerts.Hook, hook.id).created_by_id == second.id
      assert [%{broken_reason: nil}] = Techat.RoomAlerts.list_hooks(Scope.for_member(second))
      assert healthy_post?(hook)
    end

    test "to the owner who deactivated their maker", %{owner: owner, room: room, hook: hook} do
      second = owner_fixture()
      :ok = Techat.Chat.Memberships.insert_membership(room.id, second.id)

      {:ok, _} = Admin.deactivate_member(Scope.for_member(second), owner.id)

      assert Repo.get!(Member, hook.agent_id).owner_id == second.id
      assert [%{broken_reason: nil}] = Techat.RoomAlerts.list_hooks(Scope.for_member(second))
      assert healthy_post?(hook)
    end

    test "from the terminal, or from themself, to the longest-standing other owner", %{
      owner: owner,
      room: room,
      hook: hook
    } do
      older = owner_fixture()
      _newer = owner_fixture()
      :ok = Techat.Chat.Memberships.insert_membership(room.id, older.id)

      {:ok, _} = Admin.remove_owner(:operator, owner.id)
      assert Repo.get!(Member, hook.agent_id).owner_id == older.id

      # Back to the first owner, who then takes the role from themself.
      {:ok, _} = Admin.make_owner(:operator, owner.id)

      Repo.update_all(from(a in Member, where: a.id == ^hook.agent_id),
        set: [owner_id: owner.id]
      )

      {:ok, _} = Admin.remove_owner(Scope.for_member(owner), owner.id)
      assert Repo.get!(Member, hook.agent_id).owner_id == older.id

      {:ok, _} = Admin.deactivate_member(:operator, older.id)
      refute Repo.get!(Member, hook.agent_id).owner_id == older.id
    end

    test "to an owner not in the room: the agent leaves it and the endpoint says why", %{
      owner: owner,
      room: room,
      hook: hook
    } do
      second = owner_fixture(%{name: "Pat Second"})
      Techat.Chat.Events.subscribe(Techat.Chat.Events.room_topic(room.id))

      {:ok, _} = Admin.remove_owner(Scope.for_member(second), owner.id)

      assert Repo.get!(Member, hook.agent_id).owner_id == second.id

      refute Repo.exists?(
               from(m in Techat.Chat.Membership,
                 where: m.room_id == ^room.id and m.member_id == ^hook.agent_id
               )
             )

      assert [%{broken_reason: reason}] = Techat.RoomAlerts.list_hooks(Scope.for_member(second))
      assert reason =~ "its owner, Pat Second, is not in it"
      assert_receive {:room_updated, _}
      refute healthy_post?(hook)
    end

    test "an endpoint's agent is never given a token", %{owner: owner, hook: hook} do
      scope = Scope.for_member(owner)
      assert {:error, :not_found} = Agents.add_token(scope, hook.agent_id, "sneaky")
      assert {:error, :not_found} = Agents.new_token(scope, hook.agent_id)
      assert {:ok, []} = Agents.list_tokens(scope, hook.agent_id)

      # Any other agent still is.
      {agent, _} = agent_fixture(owner)
      assert {:ok, "tca_" <> _} = Agents.add_token(scope, agent.id, "second")
    end
  end

  # The endpoint posts (`Techat.RoomAlerts.receive_alert/3`) with its token.
  defp healthy_post?(hook) do
    hook = Repo.preload(Repo.get!(Techat.RoomAlerts.Hook, hook.id), [:room, agent: :owner])
    is_nil(Techat.RoomAlerts.broken_reason(hook))
  end

  defp active_owners,
    do: Repo.all(from(m in Member, where: m.role == "owner" and is_nil(m.deactivated_at)))
end
