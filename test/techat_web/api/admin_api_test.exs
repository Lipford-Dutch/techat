defmodule TechatWeb.Api.AdminApiTest do
  use TechatWeb.ApiCase

  import Ecto.Query

  alias Techat.Repo

  import TechatWeb.McpCase, only: [call_tool: 3, tool_ok!: 1]

  alias Techat.{Instance, Release}
  alias Techat.Accounts.PersonalTokens

  describe "/api/admin/outbound" do
    test "an owner's token with admin reads, pauses and resumes", %{owner: owner} do
      {_, token} = pat_fixture(owner, ["admin"])
      id = Instance.instance_id()

      assert %{"instance_id" => ^id, "outbound_paused" => false, "reason" => nil} =
               json!(get_api(token, "/api/admin/outbound"), 200)

      assert %{"outbound_paused" => true, "reason" => "manual", "since" => since} =
               json!(post_json(token, "/api/admin/outbound/pause", %{}), 200)

      assert is_binary(since)
      assert Instance.outbound_paused?()

      assert %{"outbound_paused" => false} =
               json!(post_json(token, "/api/admin/outbound/resume", %{}), 200)

      refute Instance.outbound_paused?()
    end

    test "an owner's token without admin is 403 insufficient_scope", %{owner: owner} do
      {_, token} = pat_fixture(owner, ["read", "write"])
      conn = get_api(token, "/api/admin/outbound")
      assert error!(conn, 403) == "insufficient_scope"

      assert get_resp_header(conn, "www-authenticate") == [
               ~s(Bearer realm="techat", error="insufficient_scope", scope="admin")
             ]
    end

    test "a person who is not an owner, and any agent, get 404", %{sam: sam, token: agent_token} do
      {_, token} = pat_fixture(sam, ["read", "write"])
      assert error!(get_api(token, "/api/admin/outbound"), 404) == "not_found"
      assert error!(get_api(agent_token, "/api/admin/outbound"), 404) == "not_found"
      assert error!(post_json(agent_token, "/api/admin/outbound/resume", %{}), 404) == "not_found"
      assert error!(get_api(nil, "/api/admin/outbound"), 401) == "unauthorized"
    end

    test "a token's admin stops working when its person is no longer an owner", %{owner: owner} do
      {_, token} = pat_fixture(owner, ["read", "admin"])
      assert json!(get_api(token, "/api/admin/outbound"), 200)

      Repo.update_all(from(m in Techat.Accounts.Member, where: m.id == ^owner.id),
        set: [role: "member"]
      )

      assert error!(get_api(token, "/api/admin/outbound"), 404) == "not_found"
    end
  end

  describe "the admin scope" do
    test "only an owner may give a token admin", %{owner: owner, sam: sam} do
      assert {:error, changeset} =
               PersonalTokens.add_token(Scope.for_member(sam), %{
                 "name" => "Sneaky",
                 "scopes" => ["read", "admin"]
               })

      assert "Only an owner can give a token admin." in errors_on(changeset).scopes

      assert {:ok, %{scopes: ["read", "admin"]}, "tcp_" <> _} =
               PersonalTokens.add_token(Scope.for_member(owner), %{
                 "name" => "Ops",
                 "scopes" => ["admin", "read"]
               })
    end
  end

  describe "techatctl token" do
    test "add makes read and write only: no admin and no start_agents unless named",
         %{sam: sam, general: general, agent: agent} do
      assert {0, :stdio, "tcp_" <> _ = token} =
               Release.outcome(["token", "add", "--owner", sam.email, "--name", "ci"])

      message = message_fixture(sam, general, "Fix it")
      conn = post_json(token, "/api/messages/#{message.id}/work", %{agent_id: agent.id})
      assert error!(conn, 403) == "insufficient_scope"

      assert [%{name: "ci", scopes: ["read", "write"]}] =
               PersonalTokens.list_tokens(Scope.for_member(sam))

      assert {0, :stdio, "tcp_" <> _ = starter} =
               Release.outcome([
                 "token",
                 "add",
                 "--owner",
                 sam.email,
                 "--name",
                 "starter",
                 "--scopes",
                 "write,start_agents"
               ])

      conn = post_json(starter, "/api/messages/#{message.id}/work", %{agent_id: agent.id})
      assert json!(conn, 201)
    end

    test "list, rotate and revoke", %{sam: sam} do
      {:ok, _} = Release.run(["token", "add", "--owner", sam.email, "--name", "ci"])
      [%{id: id}] = PersonalTokens.list_tokens(Scope.for_member(sam))

      assert {0, :stdio, line} = Release.outcome(["token", "list", "--owner", sam.email])
      assert line == "#{id}\tci\tread,write\tnever"

      assert {0, :stdio, "tcp_" <> _ = rotated} =
               Release.outcome(["token", "rotate", "#{id}", "--owner", sam.email])

      assert json!(get_api(rotated, "/api/rooms"), 200)

      assert {0, :stdio, "Token revoked."} =
               Release.outcome(["token", "revoke", "#{id}", "--owner", sam.email])

      assert error!(get_api(rotated, "/api/rooms"), 401) == "unauthorized"

      assert {1, :stderr, _} =
               Release.outcome(["token", "revoke", "#{id}", "--owner", sam.email])

      assert {1, :stderr, text} =
               Release.outcome(["token", "list", "--owner", "nobody@example.com"])

      assert text =~ "No active person"
    end

    test "a non-owner cannot make an admin token from the command line", %{sam: sam} do
      assert {1, :stderr, text} =
               Release.outcome([
                 "token",
                 "add",
                 "--owner",
                 sam.email,
                 "--name",
                 "x",
                 "--scopes",
                 "admin"
               ])

      assert text =~ "Only an owner can give a token admin."
    end
  end

  describe "rotation" do
    test "the old value stops working at once; name and scopes stay", %{sam: sam} do
      {record, old} = pat_fixture(sam, ["read"])
      assert json!(get_api(old, "/api/rooms"), 200)

      {:ok, rotated, new} = PersonalTokens.rotate_token(Scope.for_member(sam), record.id)
      assert rotated.name == record.name and rotated.scopes == ["read"]
      assert new != old
      assert error!(get_api(old, "/api/rooms"), 401) == "unauthorized"
      assert json!(get_api(new, "/api/rooms"), 200)

      # Through MCP too.
      {text, _} = tool_ok!(call_tool(new, "list_rooms", %{}))
      assert text =~ "general"
    end

    test "only its person may rotate it, and never through a token", %{owner: owner, sam: sam} do
      {record, _} = pat_fixture(sam)

      assert {:error, :not_found} =
               PersonalTokens.rotate_token(Scope.for_member(owner), record.id)

      token_scope = %{Scope.for_member(sam) | token_scopes: ["read", "write"]}
      assert {:error, :not_found} = PersonalTokens.rotate_token(token_scope, record.id)
    end
  end

  defp errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, _} -> message end)
  end
end
