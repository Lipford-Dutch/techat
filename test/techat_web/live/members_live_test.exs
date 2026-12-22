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
      html = view |> form("#invite-form") |> render_submit()

      [_, token] = Regex.run(~r{/invite\?token=([A-Za-z0-9_-]+)}, html)
      assert Invites.get_pending(token)
      assert {:ok, [_]} = Invites.list_pending(scope)

      {:ok, view, _} = live(conn, ~p"/members")
      refute render(view) =~ token
    end

    test "in the desktop app on this computer, says invite links work only here", %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/members")
      assert has_element?(view, ~s(#invite-desktop-app[phx-hook="DesktopApp"]))
      refute has_element?(view, "#invite-local-only")

      # The page says it runs in the desktop app; this install's links are
      # on localhost.
      render_hook(view, "desktop_app", %{})

      assert has_element?(
               view,
               "#invite-local-only",
               "Links made here work only on this computer"
             )

      assert has_element?(view, "#invite-form")
    end

    test "only a loopback address counts as this computer" do
      for link <-
            ~w(http://localhost:4000/ http://127.0.0.1:52530/ http://127.8.0.1/ http://[::1]:4000/) do
        assert TechatWeb.MembersLive.loopback_url?(link), link
      end

      for link <-
            ~w(https://chat.example.com/ http://192.168.1.4:4000/ http://10.0.0.2/ http://[::]/ http://localhost.example.com/) do
        refute TechatWeb.MembersLive.loopback_url?(link), link
      end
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

    test "Revoke on an invite asks first", %{conn: conn, owner: owner} do
      {invite, _token} = invite_fixture(owner)
      {:ok, view, _} = live(conn, ~p"/members")

      assert has_element?(
               view,
               ~s(#invite-#{invite.id} button[data-confirm="Revoke this invite? Its link stops working."])
             )
    end

    test "makes a member an owner, who then sees Members", %{conn: conn} do
      member = member_fixture(%{"name" => "Sam Lee"})
      {:ok, view, _} = live(conn, ~p"/members")

      button = element(view, "#member-#{member.id} button", "Make owner")

      assert render(button) =~
               "Sam Lee will be able to invite and deactivate people, manage connections and make others owners."

      assert render_click(button) =~ "Sam Lee is now an owner."
      assert has_element?(view, "#member-#{member.id}", "owner")
      assert Repo.get!(Member, member.id).role == "owner"

      assert {:ok, _view, _} = live(sign_in_member(build_conn(), member), ~p"/members")
    end

    test "takes the role from another owner, whose owner pages close at once", %{conn: conn} do
      second = owner_fixture(%{"name" => "Pat Second"})
      second_conn = sign_in_member(build_conn(), second)
      {:ok, second_members, _} = live(second_conn, ~p"/members")
      {:ok, second_admin, _} = live(second_conn, ~p"/admin")

      {:ok, view, _} = live(conn, ~p"/members")
      button = element(view, "#member-#{second.id} button", "Remove owner")
      assert render(button) =~ "data-confirm"
      assert render_click(button) =~ "Pat Second is no longer an owner."

      assert_redirect(second_members, "/")
      assert_redirect(second_admin, "/")
      assert Repo.get!(Member, second.id).role == "member"
      assert_raise TechatWeb.NotFoundError, fn -> live(second_conn, ~p"/members") end
    end

    test "can take the role from themself only while another owner is active", %{
      conn: conn,
      owner: owner
    } do
      {:ok, view, _} = live(conn, ~p"/members")
      refute has_element?(view, "#remove-own-owner")
      # A hand-sent event is refused by the context.
      assert render_hook(view, "remove_owner", %{"id" => "#{owner.id}"}) =~
               "That is the last active owner."

      _second = owner_fixture()
      {:ok, view, _} = live(conn, ~p"/members")
      view |> element("#remove-own-owner") |> render_click()
      assert_redirect(view, "/")
      assert Repo.get!(Member, owner.id).role == "member"
    end

    test "reactivating says what comes back and what is made again", %{conn: conn} do
      member = member_fixture(%{"name" => "Rae Member"})
      {:ok, view, _} = live(conn, ~p"/members")

      deactivate = element(view, "#member-#{member.id} button", "Deactivate")
      assert render(deactivate) =~ "personal access tokens and connectors are revoked"
      render_click(deactivate)

      html = view |> element("#member-#{member.id} button", "Reactivate") |> render_click()
      assert html =~ "agents&#39; tokens work again"
      assert html =~ "makes new ones on their profile"
    end

    test "hand-made owner events with a wrong shape leave the page alive", %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/members")

      for event <- ["make_owner", "remove_owner"] do
        render_hook(view, event, %{})
        render_hook(view, event, %{"id" => %{"x" => "1"}})
        render_hook(view, event, %{"id" => "999999"})
      end

      assert Process.alive?(view.pid)
    end
  end
end
