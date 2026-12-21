defmodule Techat.GuestsTest do
  @moduledoc """
  The guest role (#98): a guest sees only the rooms they were added to and
  their direct messages, and every context function a guest may not use
  answers the ordinary refusal and changes nothing.
  """
  use Techat.DataCase, async: true

  import Ecto.Query
  import Techat.AccountsFixtures
  import Techat.ChatFixtures
  import Techat.WorkFixtures

  alias Techat.{Chat, Repo, Search, Work}
  alias Techat.Accounts.{Admin, Agents, Invites, Member, PersonalTokens, Scope}
  alias Techat.Chat.{Access, Membership, Message, Room}

  setup do
    owner = owner_fixture(%{"name" => "Olive Owner"})
    sam = member_fixture(%{"name" => "Sam Member"})
    stranger = member_fixture(%{"name" => "Stan Stranger"})

    client = room_fixture(sam, %{"name" => "Client"})
    ops = room_fixture(sam, %{"name" => "Ops"})
    inner = room_fixture(sam, %{"name" => "Inner", "kind" => "private"})
    {:ok, _} = Chat.add_member(Scope.for_member(sam), inner.id, owner.id)

    guest = guest_fixture([client], %{"name" => "Gail Guest"})
    {agent, _token} = agent_fixture(sam, %{name: "Claude", rooms: [client]})

    message = message_fixture(sam, client, "Welcome to the client room")

    %{
      owner: owner,
      sam: sam,
      stranger: stranger,
      client: client,
      ops: ops,
      inner: inner,
      guest: guest,
      gs: Scope.for_member(guest),
      agent: agent,
      message: message
    }
  end

  # What a refused call must leave as it was.
  defp snapshot do
    %{
      rooms: Repo.all(from(r in Room, order_by: r.id, select: {r.id, r.name, r.archived_at})),
      memberships:
        Repo.all(
          from(m in Membership,
            order_by: [m.room_id, m.member_id],
            select: {m.room_id, m.member_id}
          )
        ),
      members: Repo.aggregate(Member, :count),
      pins: Repo.aggregate(from(m in Message, where: not is_nil(m.pinned_at)), :count),
      tokens: Repo.aggregate(Techat.Accounts.PersonalToken, :count),
      connectors: Repo.aggregate(Techat.Work.Connector, :count),
      requests: Repo.aggregate(Techat.Work.Request, :count),
      starters: Repo.aggregate(Techat.Work.Starter, :count)
    }
  end

  describe "every refused context function" do
    test "answers the ordinary refusal and changes nothing", ctx do
      %{gs: gs, client: client, ops: ops, inner: inner, message: message} = ctx
      %{agent: agent, stranger: stranger, sam: sam, guest: guest} = ctx

      calls = [
        {"create a room", fn -> Chat.create_room(gs, %{"name" => "Mine", "kind" => "open"}) end},
        {"create a private room",
         fn -> Chat.create_room(gs, %{"name" => "Hidden", "kind" => "private"}) end},
        {"join an open room", fn -> Chat.join_room(gs, ops.id) end},
        {"join a private room", fn -> Chat.join_room(gs, inner.id) end},
        {"add someone to their room", fn -> Chat.add_member(gs, client.id, stranger.id) end},
        {"rename their room", fn -> Chat.rename_room(gs, client.id, %{"name" => "Renamed"}) end},
        {"archive their room", fn -> Chat.archive_room(gs, client.id) end},
        {"unarchive their room", fn -> Chat.unarchive_room(gs, client.id) end},
        {"pin", fn -> Chat.pin_message(gs, message.id) end},
        {"start a direct message with a stranger",
         fn -> Chat.start_direct(gs, [stranger.id]) end},
        {"add an agent", fn -> Agents.add_agent(gs, %{"name" => "Mine"}) end},
        {"add someone's agent to a room", fn -> Agents.add_to_room(gs, agent.id, client.id) end},
        {"make a personal access token",
         fn -> PersonalTokens.add_token(gs, %{"name" => "Script", "scopes" => ["read"]}) end},
        {"make a connector", fn -> Work.add_connector(gs, %{"name" => "Laptop"}) end},
        {"ask an agent to start", fn -> Work.ask_to_start(gs, message.id, agent.id) end},
        {"post and ask an agent to start",
         fn ->
           Work.post_and_ask(gs, client, %{"body" => "Go", "agent_id" => to_string(agent.id)})
         end},
        {"be put on an agent's allow-list",
         fn -> Work.allow_starter(Scope.for_member(sam), agent.id, guest.id) end},
        {"invite someone", fn -> Invites.create_invite(gs) end},
        {"list members", fn -> Admin.list_members(gs) end},
        {"make someone a guest", fn -> Admin.make_guest(gs, stranger.id) end},
        {"make themself a member", fn -> Admin.make_member(gs, guest.id) end}
      ]

      for {what, call} <- calls do
        before = snapshot()
        result = call.()
        assert match?({:error, _}, result), "#{what}: #{inspect(result)}"
        assert snapshot() == before, "#{what} changed something"
      end
    end

    test "lists come back empty", %{gs: gs, client: client, agent: agent} do
      assert {[], _, false} = Chat.list_open_rooms(gs)
      assert Chat.list_addable_members(gs, client) == []
      assert Agents.list_agents(gs) == []
      assert Agents.list_other_agents(gs) == []
      assert Agents.list_agent_rooms(gs, agent) == []
      assert PersonalTokens.list_tokens(gs) == []
      assert Work.list_connectors(gs) == []
      assert Work.startable_agents(gs, client) == []
      refute Chat.can_manage?(gs, client)
    end
  end

  describe "what a guest sees" do
    test "only the rooms they were added to", %{gs: gs, client: client, ops: ops, inner: inner} do
      assert {:ok, _} = Chat.get_room(gs, client.slug)
      assert {:error, :not_found} = Chat.get_room(gs, ops.slug)
      assert {:error, :not_found} = Chat.get_room(gs, "general")
      assert {:error, :not_found} = Chat.get_room_by_id(gs, inner.id)
      assert Enum.map(Chat.list_my_rooms(gs), & &1.id) == [client.id]
      refute Chat.can_read?(gs, ops)
      assert {:error, :not_found} = Chat.list_messages(gs, ops)
    end

    test "read, post, reply and react in their room", %{gs: gs, client: client, message: message} do
      assert {:ok, [_ | _], _more?} = Chat.list_messages(gs, client)
      assert {:ok, post} = Chat.create_message(gs, client, %{"body" => "Hello from the client"})

      assert {:ok, _reply} =
               Chat.create_message(gs, client, %{"body" => "A reply", "parent_id" => post.id})

      assert {:ok, :added, _} = Chat.toggle_reaction(gs, message.id, "thumbs_up")
      assert Chat.list_pins(gs, client) == []
    end

    test "search finds messages only in their rooms", ctx do
      %{gs: gs, sam: sam, ops: ops} = ctx
      message_fixture(sam, ops, "Welcome to ops, the secret plan")

      assert {:ok, %{results: results}} = Search.search(gs, "welcome")
      assert Enum.map(results, & &1.body) == ["Welcome to the client room"]
    end

    test "names: only the people who share a room with them", ctx do
      %{gs: gs, sam: sam, stranger: stranger, guest: guest, agent: agent} = ctx

      authors = Enum.map(Search.list_authors(gs), & &1.id)
      assert sam.id in authors and guest.id in authors and agent.id in authors
      refute stranger.id in authors

      assert Enum.map(Chat.list_direct_choices(gs), & &1.id) == [sam.id]
    end

    test "a direct message only with someone who shares a room", ctx do
      %{gs: gs, sam: sam, stranger: stranger, guest: guest} = ctx

      assert {:ok, dm} = Chat.start_direct(gs, [sam.id])
      assert Chat.can_read?(gs, dm)
      assert {:error, :no_member} = Chat.start_direct(gs, [sam.id, stranger.id])

      # Nor may a member start one with a guest they share no room with.
      assert {:error, :no_member} = Chat.start_direct(Scope.for_member(stranger), [guest.id])
      refute guest.id in Enum.map(Chat.list_direct_choices(Scope.for_member(stranger)), & &1.id)
      assert guest.id in Enum.map(Chat.list_direct_choices(Scope.for_member(sam)), & &1.id)
    end

    test "the @ list holds only their room's members", %{gs: gs, client: client} = ctx do
      ids = Enum.map(Chat.list_room_members(gs, client), & &1.id)
      assert Enum.sort(ids) == Enum.sort([ctx.sam.id, ctx.guest.id, ctx.agent.id])
      assert Chat.list_room_members(gs, ctx.ops) == []
    end

    test "a guest is mentioned only in a room they are in", ctx do
      %{sam: sam, ops: ops, client: client, guest: guest} = ctx

      {:ok, here} =
        Chat.create_message(Scope.for_member(sam), client, %{"body" => "@Gail Guest hi"})

      {:ok, there} =
        Chat.create_message(Scope.for_member(sam), ops, %{"body" => "@Gail Guest hi"})

      ids = fn m -> Enum.map(Repo.preload(m, :mentions).mentions, & &1.member_id) end
      assert ids.(here) == [guest.id]
      assert ids.(there) == []
    end
  end

  describe "a member adds a guest to a room" do
    test "to an open room, which a member joins by themself", ctx do
      %{sam: sam, ops: ops, guest: guest, stranger: stranger, gs: gs} = ctx
      sam_scope = Scope.for_member(sam)

      assert guest.id in Enum.map(Chat.list_addable_members(sam_scope, ops), & &1.id)
      refute stranger.id in Enum.map(Chat.list_addable_members(sam_scope, ops), & &1.id)
      assert {:error, :no_member} = Chat.add_member(sam_scope, ops.id, stranger.id)

      assert {:ok, _} = Chat.add_member(sam_scope, ops.id, guest.id)
      assert {:ok, _} = Chat.get_room(gs, ops.slug)
    end
  end

  describe "making a member a guest" do
    test "keeps the rooms the owner leaves, revokes tokens and connectors", ctx do
      %{owner: owner, stranger: stranger, client: client, ops: ops} = ctx
      os = Scope.for_member(owner)
      {:ok, _} = Chat.join_room(Scope.for_member(stranger), client.id)
      {:ok, _} = Chat.join_room(Scope.for_member(stranger), ops.id)
      pat_fixture(stranger)
      connector_fixture(stranger)

      {:ok, rooms} = Admin.guest_room_choices(os, stranger.id)
      assert ops.id in Enum.map(rooms, & &1.id)

      assert {:ok, %Member{role: "guest"}} = Admin.make_guest(os, stranger.id, [ops.id])

      ss = Scope.for_member(stranger)
      assert Access.guest?(ss)

      assert Enum.map(Chat.list_my_rooms(ss), & &1.slug) |> Enum.sort() ==
               Enum.sort(["general", client.slug])

      refute Chat.can_read?(ss, ops)
      assert PersonalTokens.list_tokens(ss) == []

      assert Repo.aggregate(
               from(t in Techat.Accounts.PersonalToken, where: t.member_id == ^stranger.id),
               :count
             ) == 0

      assert Repo.aggregate(
               from(c in Techat.Work.Connector, where: c.member_id == ^stranger.id),
               :count
             ) == 0

      assert {:ok, %Member{role: "member"}} = Admin.make_member(os, stranger.id)
      assert Chat.can_read?(Scope.for_member(stranger), ops)
    end

    test "is refused while they have agents", %{owner: owner, sam: sam} do
      assert {:error, :has_agents} = Admin.make_guest(Scope.for_member(owner), sam.id)
      assert Repo.get!(Member, sam.id).role == "member"
    end

    test "is refused for an owner, and a guest is not made an owner", ctx do
      os = Scope.for_member(ctx.owner)
      assert {:error, :owner} = Admin.make_guest(os, ctx.owner.id)
      assert {:error, :guest} = Admin.make_owner(os, ctx.guest.id)
    end

    test "tells their open pages", %{owner: owner, stranger: stranger} do
      Phoenix.PubSub.subscribe(Techat.PubSub, Admin.access_topic(stranger.id))
      {:ok, _} = Admin.make_guest(Scope.for_member(owner), stranger.id)
      assert_receive :access_changed
    end

    test "a token made before stops working", %{owner: owner, stranger: stranger} do
      {_record, token} = pat_fixture(stranger)
      assert {:ok, _} = PersonalTokens.authenticate(token)
      Repo.update_all(from(m in Member, where: m.id == ^stranger.id), set: [role: "guest"])
      assert :error = PersonalTokens.authenticate(token)
      _ = owner
    end
  end

  describe "guest invites" do
    test "name their rooms and land the guest there only", %{owner: owner, client: client} do
      os = Scope.for_member(owner)
      assert {:error, :no_rooms} = Invites.create_invite(os, role: "guest", room_ids: [])

      {:ok, invite, token} = Invites.create_invite(os, role: "guest", room_ids: [client.id])
      assert invite.role == "guest"
      assert Enum.map(Invites.invite_rooms(invite), & &1.id) == [client.id]

      {:ok, member} =
        Invites.accept_invite(token, %{
          "name" => "Cleo Client",
          "email" => "cleo@example.com",
          "password" => valid_member_password()
        })

      assert member.role == "guest"
      assert Enum.map(Chat.list_my_rooms(Scope.for_member(member)), & &1.id) == [client.id]
    end

    test "cannot name a private room the owner may not read", %{owner: owner, ops: ops} = ctx do
      hidden = room_fixture(ctx.sam, %{"name" => "Sam only", "kind" => "private"})
      os = Scope.for_member(owner)
      assert {:error, :no_rooms} = Invites.create_invite(os, role: "guest", room_ids: [hidden.id])

      assert {:ok, invite, _} =
               Invites.create_invite(os, role: "guest", room_ids: [hidden.id, ops.id])

      assert invite.room_ids == [ops.id]
    end

    test "a member invite is a member, in the rooms everyone joins", %{owner: owner} do
      {:ok, invite, _} = Invites.create_invite(Scope.for_member(owner))
      assert invite.role == "member"
    end
  end

  describe "photos" do
    test "a guest sees the face of someone who shares a room or a direct message only", ctx do
      %{gs: gs, guest: guest, sam: sam, stranger: stranger, agent: agent} = ctx
      png = Techat.UploadsFixtures.png()
      photo = fn m -> Techat.UploadsFixtures.temp_file(png, "#{m.id}.png") end
      {:ok, sam} = Techat.Uploads.set_photo(Scope.for_member(sam), sam.id, photo.(sam))

      {:ok, stranger} =
        Techat.Uploads.set_photo(Scope.for_member(stranger), stranger.id, photo.(stranger))

      {:ok, guest} = Techat.Uploads.set_photo(gs, guest.id, photo.(guest))
      Repo.update_all(from(m in Member, where: m.id == ^agent.id), set: [photo_id: sam.photo_id])

      assert {:ok, _} = Techat.Uploads.get_photo(gs, guest.photo_id)
      assert {:ok, _} = Techat.Uploads.get_photo(gs, sam.photo_id)
      assert {:error, :not_found} = Techat.Uploads.get_photo(gs, stranger.photo_id)

      # A member sees every face, as before.
      assert {:ok, _} = Techat.Uploads.get_photo(Scope.for_member(sam), stranger.photo_id)
      assert {:ok, _} = Techat.Uploads.get_photo(Scope.for_member(stranger), guest.photo_id)

      # A direct message is shared too.
      {:ok, _} = Chat.join_room(Scope.for_member(stranger), ctx.client.id)
      {:ok, _dm} = Chat.start_direct(gs, [stranger.id])
      {:ok, _} = Chat.leave_room(Scope.for_member(stranger), ctx.client.id)
      assert {:ok, _} = Techat.Uploads.get_photo(gs, stranger.photo_id)
    end
  end

  describe "a guest invite at accept" do
    defp join(token, name) do
      Invites.accept_invite(token, %{
        "name" => name,
        "email" => "#{String.downcase(name)}@example.com",
        "password" => valid_member_password()
      })
    end

    defp people, do: Repo.aggregate(from(m in Member, where: m.kind == "person"), :count)

    test "drops a private room its maker has left", ctx do
      %{owner: owner, client: client, inner: inner} = ctx
      os = Scope.for_member(owner)

      {:ok, invite, token} =
        Invites.create_invite(os, role: "guest", room_ids: [client.id, inner.id])

      assert Enum.map(Invites.invite_rooms(invite), & &1.id) |> Enum.sort() == [
               client.id,
               inner.id
             ]

      {:ok, _} = Chat.leave_room(os, inner.id)
      assert Enum.map(Invites.invite_rooms(invite), & &1.id) == [client.id]

      {:ok, guest} = join(token, "Cleo")
      assert Enum.map(Chat.list_my_rooms(Scope.for_member(guest)), & &1.id) == [client.id]
    end

    test "is refused when no room is left, and makes no one", ctx do
      %{owner: owner, sam: sam, client: client, inner: inner} = ctx
      os = Scope.for_member(owner)

      {:ok, private, private_token} =
        Invites.create_invite(os, role: "guest", room_ids: [inner.id])

      {:ok, archived, archived_token} =
        Invites.create_invite(os, role: "guest", room_ids: [client.id])

      {:ok, _} = Chat.leave_room(os, inner.id)
      {:ok, _} = Chat.archive_room(Scope.for_member(sam), client.id)

      before = people()

      for {invite, token} <- [{private, private_token}, {archived, archived_token}] do
        # Still found, so the page can say it has no room; never accepted.
        assert %{id: id} = Invites.get_pending(token)
        assert id == invite.id
        assert Invites.invite_rooms(invite) == []
        assert Invites.usable(invite) == {:error, :no_rooms}
        assert {:error, :no_rooms} = join(token, "Nobody#{invite.id}")
        assert Repo.get!(Techat.Accounts.Invite, invite.id).used_at == nil
      end

      assert people() == before
    end

    test "from an owner no longer an active owner works no more, as a revoked link", ctx do
      %{owner: owner, sam: sam, client: client} = ctx
      {:ok, _} = Admin.make_owner(Scope.for_member(owner), sam.id)
      os = Scope.for_member(owner)
      {:ok, _, member_token} = Invites.create_invite(os)
      {:ok, _, guest_token} = Invites.create_invite(os, role: "guest", room_ids: [client.id])

      {:ok, _} = Admin.remove_owner(Scope.for_member(sam), owner.id)
      before = people()

      for token <- [member_token, guest_token] do
        assert Invites.get_pending(token) == nil
        assert {:error, :invalid_invite} = join(token, "Late#{byte_size(token)}")
      end

      {:ok, _} = Admin.make_owner(Scope.for_member(sam), owner.id)
      {:ok, _} = Admin.deactivate_member(Scope.for_member(sam), owner.id)
      assert Invites.get_pending(member_token) == nil
      assert {:error, :invalid_invite} = join(member_token, "Later")
      assert people() == before
    end

    test "made at the terminal keeps its rooms", %{owner: owner, inner: inner} do
      {:ok, invite, token} = Invites.create_invite(:operator, role: "guest", room_ids: [inner.id])
      {:ok, _} = Chat.leave_room(Scope.for_member(owner), inner.id)
      assert Enum.map(Invites.invite_rooms(invite), & &1.id) == [inner.id]

      {:ok, guest} = join(token, "Tess")
      assert Enum.map(Chat.list_my_rooms(Scope.for_member(guest)), & &1.id) == [inner.id]
    end

    test "Members names only the rooms its viewer may read", ctx do
      %{owner: owner, sam: sam, client: client, inner: inner} = ctx
      {:ok, _} = Admin.make_owner(Scope.for_member(owner), sam.id)
      outsider = owner_fixture(%{"name" => "Otto Owner"})

      {:ok, invite, _} =
        Invites.create_invite(Scope.for_member(owner),
          role: "guest",
          room_ids: [client.id, inner.id]
        )

      assert {[%{id: id}], 1} = Invites.invite_rooms_for(Scope.for_member(outsider), invite)
      assert id == client.id
      assert {rooms, 0} = Invites.invite_rooms_for(Scope.for_member(owner), invite)
      assert length(rooms) == 2
    end
  end
end
