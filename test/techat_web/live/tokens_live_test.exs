defmodule TechatWeb.TokensLiveTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Techat.Accounts.PersonalTokens

  setup :register_and_sign_in_member

  test "makes a token with read and write by default, shown once, then revokes it", %{
    conn: conn,
    member: member
  } do
    {:ok, view, html} = live(conn, ~p"/settings/tokens")
    assert html =~ "Personal access tokens"
    assert has_element?(view, "#no-pats")
    assert has_element?(view, "#pat-scope-read[checked]")
    assert has_element?(view, "#pat-scope-write[checked]")
    refute has_element?(view, "#pat-scope-start_agents[checked]")

    view
    |> form("#pat-form", pat: %{"name" => "CI", "scopes" => ["read", "write"]})
    |> render_submit()

    token =
      view
      |> element("#new-pat-token")
      |> render()
      |> then(&Regex.run(~r/tcp_[1-9A-HJ-NP-Za-km-z]{43}/, &1))
      |> hd()

    assert {:ok, %{member: %{id: id}, token_scopes: ["read", "write"]}} =
             PersonalTokens.authenticate(token)

    assert id == member.id

    [record] = PersonalTokens.list_tokens(Techat.Accounts.Scope.for_member(member))
    assert has_element?(view, "#pat-#{record.id}", "CI")
    assert has_element?(view, "#pat-#{record.id}", "Read, Write")

    # Shown once: a fresh page has no token on it.
    {:ok, fresh, _} = live(conn, ~p"/settings/tokens")
    refute has_element?(fresh, "#new-pat-token")
    refute render(fresh) =~ token

    view |> element("#pat-#{record.id} button", "Revoke") |> render_click()
    refute has_element?(view, "#pat-#{record.id}")
    refute has_element?(view, "#new-pat-box")
    assert PersonalTokens.authenticate(token) == :error
  end

  test "no scope chosen says so and makes nothing", %{conn: conn, member: member} do
    {:ok, view, _} = live(conn, ~p"/settings/tokens")

    html = render_submit(view, "add_pat", %{"pat" => %{"name" => "Nothing"}})
    assert html =~ "Choose at least one."
    assert PersonalTokens.list_tokens(Techat.Accounts.Scope.for_member(member)) == []
  end

  test "hand-made events with a wrong shape leave the page alive", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/settings/tokens")

    render_hook(view, "add_pat", %{"pat" => ["x"]})
    render_hook(view, "add_pat", %{"pat" => %{"name" => "X", "scopes" => "read"}})
    render_hook(view, "add_pat", %{"pat" => %{"name" => "X", "scopes" => [%{}, "admin"]}})
    render_hook(view, "validate_pat", %{"pat" => %{"scopes" => [1]}})
    render_hook(view, "revoke_pat", %{"id" => "999999"})
    render_hook(view, "revoke_pat", %{"id" => ["1"]})
    assert Process.alive?(view.pid)
  end

  test "a non-owner cannot request admin by hand", %{conn: conn, scope: scope} do
    {:ok, view, _} = live(conn, ~p"/settings/tokens")
    params = %{"pat" => %{"name" => "Ops", "scopes" => ["read", "admin"]}}

    assert render_submit(view, "add_pat", params) =~ "Only an owner can give a token admin."
    refute has_element?(view, "#new-pat-token")
    assert PersonalTokens.list_tokens(scope) == []
  end

  test "a person who is not an owner is never offered admin", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/settings/tokens")
    refute has_element?(view, "#pat-scope-admin")
    assert has_element?(view, "#pat-scope-start_agents")
  end

  describe "an owner" do
    setup %{conn: conn} do
      owner = owner_fixture(%{name: "Olive"})
      %{conn: sign_in_member(conn, owner), owner: owner}
    end

    test "may choose admin, off by default; Rotate gives a new value", %{conn: conn, owner: owner} do
      {:ok, view, _} = live(conn, ~p"/settings/tokens")
      assert has_element?(view, "#pat-scope-admin")
      refute has_element?(view, "#pat-scope-admin[checked]")
      refute has_element?(view, "#pat-scope-start_agents[checked]")

      view
      |> form("#pat-form", pat: %{"name" => "Ops", "scopes" => ["read", "admin"]})
      |> render_submit()

      [record] = PersonalTokens.list_tokens(Techat.Accounts.Scope.for_member(owner))
      assert record.scopes == ["read", "admin"]
      assert has_element?(view, "#pat-#{record.id}", "Read, Admin")
      first = view |> element("#new-pat-token") |> render()

      view |> element("#pat-#{record.id} button", "Rotate") |> render_click()
      second = view |> element("#new-pat-token") |> render()
      assert first != second
    end
  end
end
