defmodule TechatWeb.GuestLiveTest do
  @moduledoc "The guest role (#98) in the pages: what a guest may open and see."
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest
  import Techat.ChatFixtures
  import Ecto.Query

  alias Techat.{Chat, Repo}
  alias Techat.Accounts.{Admin, Invites, Member, Scope}

  setup %{conn: conn} do
    owner = owner_fixture(%{"name" => "Olive Owner"})
    sam = member_fixture(%{"name" => "Sam Member"})
    client = room_fixture(sam, %{"name" => "Client"})
    ops = room_fixture(sam, %{"name" => "Ops"})
    guest = guest_fixture([client], %{"name" => "Gail Guest"})

    %{
      conn: conn,
      guest_conn: sign_in_member(conn, guest),
      owner: owner,
      sam: sam,
      client: client,
      ops: ops,
      guest: guest
    }
  end

  describe "a guest" do
    test "gets 404 on the pages a guest may not open, by typed address too", ctx do
      %{guest_conn: conn, ops: ops} = ctx

      for path <-
            ~w(/agents /agents/1 /work /rooms /rooms/new /members /admin /settings/tokens) do
        assert_error_sent 404, fn -> get(conn, path) end
      end

      for slug <- [ops.slug, "general"] do
        assert_error_sent 404, fn -> get(conn, ~p"/rooms/#{slug}") end
        assert_raise TechatWeb.NotFoundError, fn -> live(conn, ~p"/rooms/#{slug}") end
      end

      assert_raise TechatWeb.NotFoundError, fn -> live(conn, ~p"/rooms") end
      assert_raise TechatWeb.NotFoundError, fn -> live(conn, ~p"/agents") end
      assert_raise TechatWeb.NotFoundError, fn -> live(conn, ~p"/settings/tokens") end
    end

    test "sees one room and no Agents, Work, Browse rooms, Members or Connections", ctx do
      %{guest_conn: conn, client: client} = ctx
      {:ok, view, _} = live(conn, ~p"/rooms/#{client.slug}")

      assert has_element?(view, "#sidebar a[href='/rooms/#{client.slug}']")
      refute has_element?(view, "#sidebar a[href='/rooms/#{ctx.ops.slug}']")
      refute has_element?(view, "#sidebar a[href='/rooms/general']")

      for selector <- ~w(#work-link #browse-rooms-link #new-room-link #agents-heading) do
        refute has_element?(view, selector)
      end

      for href <- ~w(/agents /members /admin /work /rooms /rooms/new /settings/tokens) do
        refute has_element?(view, ~s(a[href="#{href}"])), href
      end
    end

    test "posts, replies and reacts, but has no pin and its hand-sent events change nothing",
         ctx do
      %{guest_conn: conn, client: client, sam: sam, guest: guest} = ctx
      message = message_fixture(sam, client, "Welcome")
      {:ok, view, _} = live(conn, ~p"/rooms/#{client.slug}")

      view |> form("#composer", message: %{body: "Hello from the client"}) |> render_submit()
      assert has_element?(view, "#messages li", "Hello from the client")

      refute has_element?(view, ~s(button[phx-click="pin"]))
      refute has_element?(view, "#rename-form")
      refute has_element?(view, "#add-member-form")

      render_click(view, "pin", %{"id" => message.id})
      render_click(view, "rename", %{"room" => %{"name" => "Mine now"}})
      render_click(view, "archive", %{})
      render_click(view, "add_member", %{"member_id" => ctx.owner.id})
      render_click(view, "join", %{})

      assert Repo.reload!(message).pinned_at == nil
      assert Repo.reload!(client).name == "Client"
      assert Repo.reload!(client).archived_at == nil
      refute Chat.member?(Scope.for_member(ctx.owner), client)

      render_click(view, "react", %{"id" => to_string(message.id), "key" => "eyes"})

      assert Repo.exists?(
               from(r in Techat.Chat.Reaction,
                 where: r.message_id == ^message.id and r.member_id == ^guest.id
               )
             )
    end

    test "has no tokens or connectors on their profile, nor a menu item for them",
         %{guest_conn: conn} do
      {:ok, view, _} = live(conn, ~p"/profile")
      refute has_element?(view, "#pats-heading")
      refute has_element?(view, "#connectors-heading")
      refute has_element?(view, "#tokens-link")
    end

    test "carries a guest badge beside their name", ctx do
      %{client: client, sam: sam, guest: guest} = ctx
      message_fixture(guest, client, "From the guest")
      {:ok, view, _} = live(sign_in_member(build_conn(), sam), ~p"/rooms/#{client.slug}")

      assert has_element?(view, "#messages li .role-badge[data-role=guest]", "guest")
      assert has_element?(view, "#room-member-#{guest.id} .role-badge[data-role=guest]")
      refute has_element?(view, "#room-member-#{sam.id} .role-badge")
    end
  end

  describe "a member sees a guest marked" do
    test "in the add-member list, New direct message and the @ list", ctx do
      %{client: client, sam: sam, guest: guest} = ctx
      secret = room_fixture(sam, %{"name" => "Secret", "kind" => "private"})
      conn = sign_in_member(build_conn(), sam)

      {:ok, view, _} = live(conn, ~p"/rooms/#{secret.slug}")

      assert has_element?(
               view,
               "#add-member-form option[value='#{guest.id}']",
               "Gail Guest (guest)"
             )

      refute has_element?(view, "#add-member-form option", "Olive Owner (guest)")

      {:ok, view, _} = live(conn, ~p"/direct/new")
      assert has_element?(view, "#direct-people li", "Gail Guest")
      assert has_element?(view, "#direct-people .role-badge[data-role=guest]")
      view |> element("#start-group") |> render_click()
      assert has_element?(view, "#new-direct-form label", "Gail Guest")
      assert has_element?(view, "#new-direct-form .role-badge[data-role=guest]")
      refute has_element?(view, "#new-direct-form .role-badge[data-role=owner]")

      {:ok, _view, html} = live(conn, ~p"/rooms/#{client.slug}")
      [members] = Regex.run(~r/data-members="([^"]*)"/, html, capture: :all_but_first)
      decoded = members |> String.replace("&quot;", "\"") |> Jason.decode!()
      assert Enum.any?(decoded, &match?(%{"name" => "Gail Guest", "guest" => true}, &1))

      # The list draws the badge for it.
      source = File.read!("lib/techat_web/components/composer_components.ex")
      assert source =~ ~s(badge.dataset.role = "guest")
    end
  end

  describe "a member made a guest" do
    test "loses the open room they had open, and Browse rooms closes", ctx do
      %{conn: conn, owner: owner, sam: sam} = ctx
      rae = member_fixture(%{"name" => "Rae Member"})
      rae_conn = sign_in_member(conn, rae)

      {:ok, room_view, _} = live(rae_conn, ~p"/rooms/#{ctx.ops.slug}")
      {:ok, browse_view, _} = live(rae_conn, ~p"/rooms")

      {:ok, _} = Admin.make_guest(Scope.for_member(owner), rae.id)

      assert_redirect(room_view, ~p"/")
      assert_redirect(browse_view, ~p"/")
      _ = sam
    end
  end

  describe "Leave room asks" do
    defp leave_confirm(view) do
      view
      |> element("button[phx-click=leave]")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.attribute("data-confirm")
      |> hd()
    end

    test "a member in an open room, who can join it again from Browse rooms", ctx do
      {:ok, view, _} = live(sign_in_member(ctx.conn, ctx.sam), ~p"/rooms/#{ctx.ops.slug}")
      assert leave_confirm(view) == "Leave this room?"
    end

    test "a guest in an open room, who cannot come back alone", ctx do
      %{guest: guest, guest_conn: conn, ops: ops, sam: sam} = ctx
      {:ok, _} = Chat.add_member(Scope.for_member(sam), ops.id, guest.id)
      {:ok, view, _} = live(conn, ~p"/rooms/#{ops.slug}")

      assert leave_confirm(view) ==
               "Leave this room? Someone in it or an owner will have to add you back."
    end

    test "a guest in their last room, who will then see no rooms", ctx do
      %{guest_conn: conn, client: client} = ctx
      {:ok, view, _} = live(conn, ~p"/rooms/#{client.slug}")

      assert leave_confirm(view) ==
               "Leave this room? Someone in it or an owner will have to add you back. " <>
                 "It is your last room: you will see no rooms until someone adds you to one."
    end
  end

  describe "the owner on Members" do
    setup %{conn: conn, owner: owner} do
      %{owner_conn: sign_in_member(conn, owner)}
    end

    test "sees each role, makes a member a guest out of rooms they choose, and back", ctx do
      %{owner_conn: conn, client: client, ops: ops, guest: guest} = ctx
      rae = member_fixture(%{"name" => "Rae Member"})
      {:ok, _} = Chat.join_room(Scope.for_member(rae), client.id)
      {:ok, _} = Chat.join_room(Scope.for_member(rae), ops.id)

      {:ok, view, _} = live(conn, ~p"/members")
      assert has_element?(view, "#member-#{guest.id} .role-badge[data-role=guest]")
      assert has_element?(view, "#member-#{ctx.owner.id} .role-badge[data-role=owner]")

      view |> element("#member-#{rae.id} button", "Make guest") |> render_click()
      assert has_element?(view, "#guest-form", "Take them out of")

      view
      |> form("#guest-form")
      |> render_submit(%{"member_id" => rae.id, "leave" => [to_string(ops.id)]})

      assert render(view) =~ "Rae Member is now a guest."
      assert Repo.get!(Member, rae.id).role == "guest"
      rs = Scope.for_member(rae)
      assert Chat.can_read?(rs, client)
      refute Chat.can_read?(rs, ops)

      view |> element("#member-#{rae.id} button", "Make member") |> render_click()
      assert Repo.get!(Member, rae.id).role == "member"
    end

    test "is told to revoke agents first", %{owner_conn: conn, sam: sam} do
      agent_fixture(sam)
      {:ok, view, _} = live(conn, ~p"/members")
      view |> element("#member-#{sam.id} button", "Make guest") |> render_click()
      html = view |> form("#guest-form") |> render_submit(%{"member_id" => sam.id})
      assert html =~ "Revoke their agents on the Agents page first."
      assert Repo.get!(Member, sam.id).role == "member"
    end

    test "makes a guest invite, shown as one while pending", ctx do
      %{owner_conn: conn, client: client} = ctx
      {:ok, view, _} = live(conn, ~p"/members")

      view |> form("#invite-form") |> render_change(%{"role" => "guest"})
      assert has_element?(view, "#invite-rooms", "Client")

      html =
        view
        |> form("#invite-form")
        |> render_submit(%{"role" => "guest", "room_ids" => [to_string(client.id)]})

      assert html =~ "Guest invite link"
      [_, token] = Regex.run(~r{/invite\?token=([A-Za-z0-9_-]+)}, html)
      assert %{role: "guest"} = Invites.get_pending(token)
      assert has_element?(view, "#invites li", "Guest of Client ·")

      # The invite page says so.
      {:ok, invite_view, _} = live(build_conn(), ~p"/invite?token=#{token}")
      assert has_element?(invite_view, "#invite-guest", "You are invited as a guest of Client.")
    end

    test "a pending guest invite names only rooms the owner may read", ctx do
      %{owner: owner, sam: sam, client: client, owner_conn: conn} = ctx
      secret = room_fixture(sam, %{"name" => "Secret", "kind" => "private"})
      {:ok, _} = Admin.make_owner(Scope.for_member(owner), sam.id)

      {:ok, _, _} =
        Invites.create_invite(Scope.for_member(sam),
          role: "guest",
          room_ids: [client.id, secret.id]
        )

      {:ok, view, _} = live(conn, ~p"/members")
      assert has_element?(view, "#invites li", "Guest of Client and 1 private room ·")
      refute render(view) =~ "Secret"
    end

    test "an invite whose rooms are gone says so, and cannot be accepted", ctx do
      %{owner: owner, sam: sam, client: client} = ctx

      {:ok, _, token} =
        Invites.create_invite(Scope.for_member(owner), role: "guest", room_ids: [client.id])

      {:ok, _} = Chat.archive_room(Scope.for_member(sam), client.id)

      {:ok, view, _} = live(build_conn(), ~p"/invite?token=#{token}")
      assert has_element?(view, "#invite-no-rooms", "Ask an owner for a new link.")
      refute has_element?(view, "#invite-form")
      refute has_element?(view, "#invite-guest")

      before = Repo.aggregate(Member, :count)

      render_hook(view, "save", %{
        "member" => %{
          "name" => "Cleo",
          "email" => "cleo@example.com",
          "password" => "a long password here"
        }
      })

      assert Repo.aggregate(Member, :count) == before
    end

    test "a guest invite without a room is refused", %{owner_conn: conn} do
      {:ok, view, _} = live(conn, ~p"/members")
      html = view |> form("#invite-form") |> render_submit(%{"role" => "guest"})
      assert html =~ "Choose at least one room for the guest."
    end
  end
end
