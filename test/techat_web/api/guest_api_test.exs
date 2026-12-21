defmodule TechatWeb.Api.GuestApiTest do
  @moduledoc """
  The guest role (#98) on the HTTP API and MCP: a guest has no tokens, and
  one made before they became a guest stops working.
  """
  use TechatWeb.ApiCase

  import Ecto.Query
  alias Techat.Repo
  alias Techat.Accounts.{Member, PersonalTokens}

  test "a guest cannot make a personal access token or a connector", %{general: general} do
    guest = guest_fixture([general])
    scope = Scope.for_member(guest)

    assert {:error, :not_found} =
             PersonalTokens.add_token(scope, %{"name" => "Script", "scopes" => ["read"]})

    assert {:error, :not_found} = Techat.Work.add_connector(scope, %{"name" => "Laptop"})
  end

  test "tokens and connectors made before becoming a guest stop working", %{sam: sam} do
    {_, token} = pat_fixture(sam, ["read", "write"])
    {_, ctoken} = connector_fixture(sam)
    assert json!(get_api(token, "/api/rooms"), 200)

    # Set directly, as a stale token would find it: the API refuses it all the same.
    Repo.update_all(from(m in Member, where: m.id == ^sam.id), set: [role: "guest"])

    assert get_api(token, "/api/rooms").status == 401
    assert post_json(token, "/mcp", %{jsonrpc: "2.0", id: 1, method: "tools/list"}).status == 401
    assert get_api(ctoken, "/api/connector/work?wait=0").status == 401
  end
end
