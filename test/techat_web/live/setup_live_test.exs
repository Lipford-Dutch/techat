defmodule TechatWeb.SetupLiveTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Techat.Accounts.Member
  alias Techat.Repo

  test "a fresh install sends every page to /setup", %{conn: conn} do
    for path <- ["/", "/sign-in", "/members", "/profile", "/invite?token=x", "/reset-password"] do
      assert redirected_to(get(conn, path)) == "/setup", "#{path} did not go to /setup"
    end

    assert redirected_to(
             post(conn, ~p"/sign-in", %{"member" => %{"email" => "a", "password" => "b"}})
           ) ==
             "/setup"
  end

  test "setup creates the owner and signs them in", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/setup")
    assert html =~ "Set up techat"
    refute html =~ ~s(id="sidebar")

    attrs = valid_member_attributes(%{"name" => "Sam Owner", "email" => "sam@example.com"})
    form = form(view, "#setup-form", member: attrs)
    render_submit(form)
    conn = follow_trigger_action(form, conn)

    assert redirected_to(conn) == "/"
    assert [%Member{role: "owner", name: "Sam Owner"}] = Repo.all(Member)

    # Lands in general, which every new person joins.
    conn = get(recycle(conn), ~p"/")
    assert redirected_to(conn) == "/rooms/general"
    html = html_response(get(recycle(conn), ~p"/rooms/general"), 200)
    assert html =~ "Sam Owner"
    assert html =~ ~s(id="composer")
  end

  test "keeps what was typed and says what to fix", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/setup")

    html =
      view
      |> form("#setup-form",
        member: %{"name" => "Sam", "email" => "sam@example.com", "password" => "short"}
      )
      |> render_submit()

    assert html =~ "Use at least 12 characters."
    assert html =~ ~s(value="sam@example.com")
    assert Repo.all(Member) == []
  end

  test "after setup, /setup answers 404", %{conn: conn} do
    owner_fixture()
    assert_error_sent 404, fn -> get(conn, ~p"/setup") end
  end

  test "two setups at once create one owner", %{conn: conn} do
    {:ok, first, _} = live(conn, ~p"/setup")
    {:ok, second, _} = live(conn, ~p"/setup")

    results =
      [first, second]
      |> Enum.map(fn view ->
        Task.async(fn ->
          view
          |> form("#setup-form", member: valid_member_attributes())
          |> render_submit()
        end)
      end)
      |> Enum.map(&Task.await/1)

    assert [%Member{role: "owner"}] = Repo.all(Member)
    assert Enum.count(results, &is_binary/1) == 1
    assert Enum.any?(results, &match?({:error, {:redirect, %{to: "/sign-in"}}}, &1))
  end
end
