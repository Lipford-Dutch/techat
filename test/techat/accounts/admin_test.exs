defmodule Techat.Accounts.AdminTest do
  use Techat.DataCase

  alias Techat.Accounts
  alias Techat.Accounts.{Admin, Member, Scope}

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
end
