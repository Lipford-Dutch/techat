defmodule Techat.Accounts.PersonalTokensTest do
  use Techat.DataCase

  import Techat.AccountsFixtures

  alias Techat.Accounts.{Admin, PersonalToken, PersonalTokens, Scope}

  setup do
    owner = owner_fixture(%{name: "Olive"})
    sam = member_fixture(%{name: "Sam"})
    %{owner: owner, sam: sam, scope: Scope.for_member(sam)}
  end

  describe "add_token/2" do
    test "shows a tcp_ token once and keeps only its digest", %{scope: scope, sam: sam} do
      {:ok, record, token} =
        PersonalTokens.add_token(scope, %{"name" => " CI ", "scopes" => ["write", "read"]})

      assert token =~ ~r/\Atcp_[1-9A-HJ-NP-Za-km-z]{43}\z/
      assert record.name == "CI"
      assert record.member_id == sam.id
      # Kept in the fixed order, whatever order they came in.
      assert record.scopes == ["read", "write"]
      assert record.token_hash == :crypto.hash(:sha256, token)
      refute inspect(record) =~ token

      [stored] = PersonalTokens.list_tokens(scope)
      assert stored.scopes == ["read", "write"]
    end

    test "start_agents is never a default", %{scope: scope} do
      assert PersonalToken.default_scopes() == ["read", "write"]
      form = PersonalTokens.change_token()
      assert Ecto.Changeset.get_field(form, :scopes) == ["read", "write"]

      {:ok, record, _} =
        PersonalTokens.add_token(scope, %{"name" => "Starter", "scopes" => ["start_agents"]})

      assert record.scopes == ["start_agents"]
    end

    test "refuses no scopes, an unknown scope or no name", %{scope: scope} do
      assert {:error, %Ecto.Changeset{} = cs} = PersonalTokens.add_token(scope, %{"name" => "A"})
      assert %{scopes: ["Choose at least one."]} = errors_on(cs)

      assert {:error, cs} =
               PersonalTokens.add_token(scope, %{"name" => "A", "scopes" => ["read", "admin"]})

      assert %{scopes: [_]} = errors_on(cs)

      assert {:error, cs} = PersonalTokens.add_token(scope, %{"name" => "", "scopes" => ["read"]})
      assert %{name: ["Enter a name."]} = errors_on(cs)
      assert PersonalTokens.list_tokens(scope) == []
    end

    test "an agent, a deactivated person or a token cannot make one", %{
      owner: owner,
      sam: sam,
      scope: scope
    } do
      {agent, _} = agent_fixture(sam)
      attrs = %{"name" => "X", "scopes" => ["read"]}

      assert PersonalTokens.add_token(Scope.for_member(agent), attrs) == {:error, :not_found}

      assert PersonalTokens.add_token(%{scope | token_scopes: ["read", "write"]}, attrs) ==
               {:error, :not_found}

      {:ok, _} = Admin.deactivate_member(Scope.for_member(owner), sam.id)
      assert PersonalTokens.add_token(scope, attrs) == {:error, :not_found}
    end

    test "at most #{PersonalTokens.max_per_person()} a person", %{scope: scope} do
      for i <- 1..PersonalTokens.max_per_person() do
        Techat.Chat.ActionLimiter.reset()
        {:ok, _, _} = PersonalTokens.add_token(scope, %{"name" => "T#{i}", "scopes" => ["read"]})
      end

      Techat.Chat.ActionLimiter.reset()

      assert PersonalTokens.add_token(scope, %{"name" => "One more", "scopes" => ["read"]}) ==
               {:error, :too_many}
    end
  end

  describe "authenticate/1" do
    test "answers a scope for the person with the token's scopes", %{sam: sam} do
      {_, token} = pat_fixture(sam, ["read"])

      assert {:ok, %Scope{member: member, token_scopes: ["read"]} = scope} =
               PersonalTokens.authenticate(token)

      assert member.id == sam.id
      assert Scope.allows?(scope, "read")
      refute Scope.allows?(scope, "write")
      refute Scope.allows?(scope, "start_agents")
    end

    test "marks the token used", %{sam: sam, scope: scope} do
      {_, token} = pat_fixture(sam)
      assert [%{last_used_at: nil}] = PersonalTokens.list_tokens(scope)
      {:ok, _} = PersonalTokens.authenticate(token)
      assert [%{last_used_at: %DateTime{}}] = PersonalTokens.list_tokens(scope)
    end

    test "refuses anything that is not a live token", %{sam: sam, owner: owner, scope: scope} do
      {record, token} = pat_fixture(sam)
      "tcp_" <> rest = token

      for bad <- [
            "",
            "tcp_",
            "tca_" <> rest,
            "tcc_" <> rest,
            token <> "1",
            "tcp_" <> String.duplicate("1", 43),
            "tcp_" <> String.duplicate("0", 43),
            nil
          ] do
        assert PersonalTokens.authenticate(bad) == :error
      end

      assert {:ok, _} = PersonalTokens.authenticate(token)

      assert :ok = PersonalTokens.revoke_token(scope, record.id)
      assert PersonalTokens.authenticate(token) == :error

      {_, token2} = pat_fixture(sam)
      {:ok, _} = Admin.deactivate_member(Scope.for_member(owner), sam.id)
      assert PersonalTokens.authenticate(token2) == :error
    end

    test "refuses bytes that are not valid UTF-8 without raising" do
      assert PersonalTokens.authenticate("tcp_" <> :binary.copy(<<255>>, 43)) == :error

      assert Techat.Base58Token.hash_token("tcc_", 43, "tcc_" <> :binary.copy(<<255>>, 43)) ==
               :error
    end
  end

  describe "revoke_token/2" do
    test "only the token's own person may revoke it", %{owner: owner, sam: sam, scope: scope} do
      {record, token} = pat_fixture(sam)

      assert PersonalTokens.revoke_token(Scope.for_member(owner), record.id) ==
               {:error, :not_found}

      assert PersonalTokens.revoke_token(%{scope | token_scopes: ["write"]}, record.id) ==
               {:error, :not_found}

      assert PersonalTokens.revoke_token(scope, "nope") == {:error, :not_found}
      assert {:ok, _} = PersonalTokens.authenticate(token)

      assert :ok = PersonalTokens.revoke_token(scope, record.id)
      assert PersonalTokens.revoke_token(scope, record.id) == {:error, :not_found}
      assert PersonalTokens.list_tokens(scope) == []
    end
  end
end
