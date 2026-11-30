defmodule TechatWeb.InviteLiveTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest
  import ExUnit.CaptureLog

  alias Techat.Accounts.{Invites, Member, Scope}
  alias Techat.Repo

  setup do
    owner = owner_fixture()
    {invite, token} = invite_fixture(owner)
    %{owner: owner, invite: invite, token: token}
  end

  test "a link asks for name, email and password and signs the new member in", %{
    conn: conn,
    token: token
  } do
    {:ok, view, html} = live(conn, ~p"/invite?token=#{token}")
    assert html =~ "Join techat"
    refute html =~ ~s(id="sidebar")

    attrs = valid_member_attributes(%{"name" => "New Person", "email" => "new@example.com"})
    form = form(view, "#invite-form", member: attrs)
    render_submit(form)
    conn = follow_trigger_action(form, conn)

    assert redirected_to(conn) == "/"

    assert %Member{role: "member", name: "New Person"} =
             Repo.get_by(Member, email: "new@example.com")

    assert redirected_to(get(recycle(conn), ~p"/")) == "/rooms/general"
    html = html_response(get(recycle(conn), ~p"/rooms/general"), 200)
    assert html =~ "New Person"
    assert html =~ ~s(id="composer")
  end

  test "a hand-made save with a wrong shape keeps the page alive", %{conn: conn, token: token} do
    {:ok, view, _} = live(conn, ~p"/invite?token=#{token}")

    html =
      render_hook(view, "save", %{"member" => %{"name" => ["a"], "email" => %{"x" => "y"}}})

    assert html =~ "Enter a name."
    assert Process.alive?(view.pid)
    assert Repo.aggregate(Member, :count) == 1
  end

  test "a used link shows a plain message", %{conn: conn, token: token} do
    {:ok, _} = Invites.accept_invite(token, valid_member_attributes())

    {:ok, view, _html} = live(conn, ~p"/invite?token=#{token}")
    assert has_element?(view, "#invite-invalid", "used, has expired or was revoked")
    refute has_element?(view, "#invite-form")
  end

  test "an expired link shows a plain message", %{conn: conn, invite: invite, token: token} do
    expire_invite(invite)
    {:ok, view, _html} = live(conn, ~p"/invite?token=#{token}")
    assert has_element?(view, "#invite-invalid")
  end

  test "a revoked link shows a plain message", %{
    conn: conn,
    owner: owner,
    invite: invite,
    token: token
  } do
    :ok = Invites.revoke_invite(Scope.for_member(owner), invite.id)
    {:ok, view, _html} = live(conn, ~p"/invite?token=#{token}")
    assert has_element?(view, "#invite-invalid")
  end

  test "a missing or nonsense token shows the same message", %{conn: conn} do
    for path <- ["/invite", "/invite?token=", "/invite?token=%00", "/invite?token[]=x"] do
      assert html_response(get(conn, path), 200) =~ "This invite link no longer works"
    end
  end

  test "two people opening one link at once make one member", %{conn: conn, token: token} do
    {:ok, first, _} = live(conn, ~p"/invite?token=#{token}")
    {:ok, second, _} = live(conn, ~p"/invite?token=#{token}")

    [first, second]
    |> Enum.map(fn view ->
      Task.async(fn ->
        view |> form("#invite-form", member: valid_member_attributes()) |> render_submit()
      end)
    end)
    |> Enum.each(&Task.await/1)

    assert Repo.aggregate(Member, :count) == 2
    assert Enum.count([first, second], &has_element?(&1, "#invite-invalid")) == 1
  end

  test "the token never reaches the log", %{conn: conn, token: token} do
    Logger.configure(level: :debug)
    on_exit(fn -> Logger.configure(level: :warning) end)

    log =
      capture_log([level: :debug], fn ->
        get(conn, ~p"/invite?token=#{token}")
        {:ok, view, _} = live(conn, ~p"/invite?token=#{token}")
        view |> form("#invite-form", member: valid_member_attributes()) |> render_submit()
      end)

    assert log =~ "/invite"
    refute log =~ token
  end
end
