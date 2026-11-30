defmodule TechatWeb.MembersLiveTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest
  import Ecto.Query

  alias Techat.Accounts
  alias Techat.Accounts.{Invites, Member}
  alias Techat.Repo

  describe "a member who is not the owner" do
    setup :register_and_sign_in_member

    test "gets 404 on the page", %{conn: conn} do
      assert_error_sent 404, fn -> get(conn, ~p"/members") end
      assert_error_sent 404, fn -> get(conn, ~p"/members?page=2") end
      assert_raise TechatWeb.NotFoundError, fn -> live(conn, ~p"/members") end
    end

    test "sees no members link", %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/profile")
      refute has_element?(view, ~s(#sidebar a[href="/members"]))
    end
  end

  describe "the owner" do
    setup :register_and_sign_in_owner

    test "sees members and pending invites", %{conn: conn, owner: owner} do
      member = member_fixture(%{"name" => "Rae Member"})
      {invite, _} = invite_fixture(owner)

      {:ok, view, _} = live(conn, ~p"/members")
      assert has_element?(view, "#member-#{member.id}", "Rae Member")
      assert has_element?(view, "#invite-#{invite.id}")
      assert has_element?(view, ~s(#sidebar a[href="/members"]))
    end

    test "creates an invite link and sees it once", %{conn: conn, scope: scope} do
      {:ok, view, _} = live(conn, ~p"/members")
      html = view |> element("#create-invite") |> render_click()

      [_, token] = Regex.run(~r{/invite\?token=([A-Za-z0-9_-]+)}, html)
      assert Invites.get_pending(token)
      assert {:ok, [_]} = Invites.list_pending(scope)

      {:ok, view, _} = live(conn, ~p"/members")
      refute render(view) =~ token
    end

    test "revokes an invite", %{conn: conn, owner: owner} do
      {invite, token} = invite_fixture(owner)
      {:ok, view, _} = live(conn, ~p"/members")

      view |> element("#invite-#{invite.id} button", "Revoke") |> render_click()
      refute has_element?(view, "#invite-#{invite.id}")
      assert Invites.get_pending(token) == nil
    end

    test "deactivating ends the member's sessions and open LiveViews at once", %{conn: conn} do
      member = member_fixture()
      member_conn = sign_in_member(build_conn(), member)
      # The browser's LiveView socket listens on this topic (its live_socket_id);
      # a "disconnect" on it closes the socket.
      TechatWeb.Endpoint.subscribe(get_session(member_conn, :live_socket_id))

      {:ok, view, _} = live(conn, ~p"/members")
      view |> element("#member-#{member.id} button", "Deactivate") |> render_click()

      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}
      assert has_element?(view, "#member-#{member.id}", "deactivated")
      assert redirected_to(get(member_conn, ~p"/")) == "/sign-in"

      view |> element("#member-#{member.id} button", "Reactivate") |> render_click()
      assert Repo.get!(Member, member.id).deactivated_at == nil
    end

    test "makes a one-time reset link", %{conn: conn} do
      member = member_fixture()
      {:ok, view, _} = live(conn, ~p"/members")

      html = view |> element("#member-#{member.id} button", "Make reset link") |> render_click()
      [_, token] = Regex.run(~r{/reset-password\?token=([A-Za-z0-9_-]+)}, html)
      assert Accounts.get_member_by_reset_token(token).id == member.id
    end

    test "a hand-made event with a wrong shape leaves the page alive", %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/members")

      render_hook(view, "deactivate", %{})
      render_hook(view, "deactivate", %{"id" => %{"x" => "1"}})
      render_hook(view, "no_such_event", %{"x" => [1]})
      assert Process.alive?(view.pid)
      assert has_element?(view, "#members")
    end

    test "has no deactivate button for themselves", %{conn: conn, owner: owner} do
      {:ok, view, _} = live(conn, ~p"/members")
      refute has_element?(view, "#member-#{owner.id} button")
    end

    test "pages the member list", %{conn: conn} do
      for _ <- 1..Techat.Accounts.Admin.page_size(), do: member_fixture()
      {:ok, view, _} = live(conn, ~p"/members")
      assert view |> element("a", "Next page") |> render_click() =~ "Previous page"
      assert {:ok, _view, _} = live(conn, ~p"/members?page=abc")
    end

    test "two owners deactivating each other at once leave one active", %{
      conn: conn,
      owner: owner
    } do
      second = owner_fixture()
      {:ok, first_view, _} = live(conn, ~p"/members")
      {:ok, second_view, _} = live(sign_in_member(build_conn(), second), ~p"/members")

      [{first_view, second}, {second_view, owner}]
      |> Enum.map(fn {view, target} ->
        Task.async(fn ->
          try do
            view |> element("#member-#{target.id} button", "Deactivate") |> render_click()
          catch
            # The view whose owner was deactivated is disconnected.
            :exit, _ -> :disconnected
          end
        end)
      end)
      |> Enum.each(&Task.await/1)

      owners = Repo.all(from m in Member, where: m.role == "owner" and is_nil(m.deactivated_at))
      assert length(owners) == 1
    end
  end
end
