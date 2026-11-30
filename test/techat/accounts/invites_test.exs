defmodule Techat.Accounts.InvitesTest do
  use Techat.DataCase

  alias Techat.Accounts.{Invite, Invites, Member, MemberToken, Scope}

  setup do
    owner = owner_fixture()
    %{owner: owner, scope: Scope.for_member(owner)}
  end

  test "only the owner makes, lists and revokes invites", %{owner: owner} do
    member = member_fixture()
    scope = Scope.for_member(member)
    {invite, _token} = invite_fixture(owner)

    assert {:error, :not_found} = Invites.create_invite(scope)
    assert {:error, :not_found} = Invites.list_pending(scope)
    assert {:error, :not_found} = Invites.revoke_invite(scope, invite.id)
    assert {:error, :not_found} = Invites.create_invite(nil)
  end

  test "the database holds only a hash of the token", %{owner: owner} do
    {invite, token} = invite_fixture(owner)
    {:ok, raw} = MemberToken.decode(token)
    stored = Repo.get!(Invite, invite.id)

    assert stored.token_hash == MemberToken.hash(raw)
    row = Repo.query!("SELECT * FROM invites WHERE id = ?", [invite.id]).rows |> hd()
    refute Enum.any?(row, &(&1 == raw or &1 == token))
  end

  test "a link works once", %{owner: owner} do
    {_invite, token} = invite_fixture(owner)

    assert {:ok, %Member{role: "member"}} =
             Invites.accept_invite(token, valid_member_attributes())

    assert Invites.get_pending(token) == nil
    assert {:error, :invalid_invite} = Invites.accept_invite(token, valid_member_attributes())
  end

  test "a link stops working after 7 days", %{owner: owner} do
    {invite, token} = invite_fixture(owner)
    assert DateTime.diff(invite.expires_at, DateTime.utc_now(), :day) in 6..7

    expire_invite(invite)
    assert Invites.get_pending(token) == nil
    assert {:error, :invalid_invite} = Invites.accept_invite(token, valid_member_attributes())
  end

  test "a revoked link stops working", %{owner: owner, scope: scope} do
    {invite, token} = invite_fixture(owner)

    assert :ok = Invites.revoke_invite(scope, invite.id)
    assert {:error, :not_found} = Invites.revoke_invite(scope, invite.id)
    assert {:error, :invalid_invite} = Invites.accept_invite(token, valid_member_attributes())
    assert {:ok, []} = Invites.list_pending(scope)
  end

  test "a form error keeps the link usable", %{owner: owner} do
    {_invite, token} = invite_fixture(owner)

    assert {:error, %Ecto.Changeset{}} =
             Invites.accept_invite(token, valid_member_attributes(%{"email" => owner.email}))

    assert {:ok, _} = Invites.accept_invite(token, valid_member_attributes())
  end

  test "nonsense tokens and ids are refused", %{scope: scope} do
    for bad <- [nil, "", "x", "%%", String.duplicate("A", 5000), 7] do
      assert Invites.get_pending(bad) == nil
      assert {:error, :invalid_invite} = Invites.accept_invite(bad, valid_member_attributes())
    end

    for bad <- ["abc", "1.5", "-1", "99999999999999999999999", nil] do
      assert {:error, :not_found} = Invites.revoke_invite(scope, bad)
    end
  end
end
