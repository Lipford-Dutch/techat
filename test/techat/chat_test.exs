defmodule Techat.ChatTest do
  use Techat.DataCase

  alias Techat.Chat
  alias Techat.Chat.{Message, Room}
  alias Techat.Accounts.{Admin, Invites, Scope}

  defp scope(member), do: Scope.for_member(member)

  setup do
    owner = owner_fixture(%{"name" => "Olive Owner"})
    sam = member_fixture(%{"name" => "Sam"})
    rae = member_fixture(%{"name" => "Rae"})
    %{owner: owner, sam: sam, rae: rae}
  end

  describe "rooms" do
    test "a slug is made from the name and a rename keeps it", %{sam: sam} do
      room = room_fixture(sam, name: "  Ops & Deploys!  ")
      assert room.name == "Ops & Deploys!"
      assert room.slug == "ops-deploys"
      assert room.created_by_id == sam.id
      assert Chat.member?(scope(sam), room)

      {:ok, renamed} = Chat.rename_room(scope(sam), room.id, %{"name" => "Releases"})
      assert renamed.name == "Releases"
      assert renamed.slug == "ops-deploys"
    end

    test "slugs: lowercase letters, digits and hyphens, unique, never a page's path",
         %{sam: sam} do
      assert room_fixture(sam, name: "Café Zürich").slug == "cafe-zurich"
      assert room_fixture(sam, name: "李小龙").slug == "room"
      assert room_fixture(sam, name: "New").slug == "new-2"
      assert room_fixture(sam, name: "General").slug == "general-2"
      assert room_fixture(sam, name: "ops").slug == "ops"
      assert room_fixture(sam, name: "OPS").slug == "ops-2"
      assert room_fixture(sam, name: String.duplicate("a", 80)).slug == String.duplicate("a", 40)
    end

    test "a bad name or kind is refused with a reason", %{sam: sam} do
      assert {:error, changeset} =
               Chat.create_room(scope(sam), %{"name" => " ", "kind" => "open"})

      assert %{name: ["Enter a name."]} = errors_on(changeset)

      assert {:error, changeset} =
               Chat.create_room(scope(sam), %{"name" => "x", "kind" => "direct"})

      assert %{kind: ["Choose open or private."]} = errors_on(changeset)

      assert {:error, changeset} =
               Chat.create_room(scope(sam), %{"name" => "a\u0000b", "kind" => "open"})

      assert %{name: [_]} = errors_on(changeset)
    end

    test "two rooms with the same name at once get two slugs", %{sam: sam, rae: rae} do
      results =
        [sam, rae]
        |> Enum.map(fn member ->
          Task.async(fn ->
            Chat.create_room(scope(member), %{"name" => "Same", "kind" => "open"})
          end)
        end)
        |> Enum.map(&Task.await/1)

      slugs = for {:ok, room} <- results, do: room.slug
      assert Enum.sort(slugs) == ["same", "same-2"]
    end

    test "only the creator or the owner renames and archives", %{owner: owner, sam: sam, rae: rae} do
      room = room_fixture(sam, name: "Sams")
      {:ok, _} = Chat.join_room(scope(rae), room.id)

      assert {:error, :not_allowed} = Chat.rename_room(scope(rae), room.id, %{"name" => "Raes"})
      assert {:error, :not_allowed} = Chat.archive_room(scope(rae), room.id)
      assert {:ok, _} = Chat.rename_room(scope(owner), room.id, %{"name" => "Owners"})
      assert {:ok, %Room{archived_at: %DateTime{}}} = Chat.archive_room(scope(sam), room.id)
      assert {:ok, %Room{archived_at: nil}} = Chat.unarchive_room(scope(owner), room.id)
    end

    test "an archived room is read-only, leaves the sidebar and comes back when unarchived",
         %{sam: sam} do
      room = room_fixture(sam, name: "Old")
      message = message_fixture(sam, room)
      {:ok, room} = Chat.archive_room(scope(sam), room.id)

      refute room.id in Enum.map(Chat.list_my_rooms(scope(sam)), & &1.id)
      assert room.id in Enum.map(Chat.list_archived_rooms(scope(sam)), & &1.id)
      assert {:ok, [_], false} = Chat.list_messages(scope(sam), room)
      assert {:error, :archived} = Chat.create_message(scope(sam), room, %{"body" => "hi"})
      assert {:error, :archived} = Chat.update_message(scope(sam), message.id, %{"body" => "x"})
      assert {:error, :archived} = Chat.delete_message(scope(sam), message.id)

      {:ok, room} = Chat.unarchive_room(scope(sam), room.id)
      assert room.id in Enum.map(Chat.list_my_rooms(scope(sam)), & &1.id)
      assert {:ok, _} = Chat.create_message(scope(sam), room, %{"body" => "back"})
    end
  end

  describe "memberships" do
    test "general exists, is open, and every new person joins it", %{owner: owner} do
      {:ok, general} = Chat.get_room(scope(owner), "general")
      assert general.kind == "open"
      assert general.join_by_default
      assert Chat.member?(scope(owner), general)

      {:ok, _invite, token} = Invites.create_invite(scope(owner))

      {:ok, newcomer} =
        Invites.accept_invite(token, valid_member_attributes(%{"name" => "Newcomer"}))

      assert Chat.member?(scope(newcomer), general)
    end

    test "the first owner joins general on setup" do
      Repo.delete_all(Techat.Chat.Membership)
      Repo.delete_all(Techat.Accounts.Member)

      {:ok, owner} = Techat.Accounts.create_first_owner(valid_member_attributes())
      {:ok, general} = Chat.get_room(scope(owner), "general")
      assert Chat.member?(scope(owner), general)
    end

    test "join and leave an open room; browse lists open rooms only", %{sam: sam, rae: rae} do
      open = room_fixture(sam, name: "Open One")
      private = room_fixture(sam, name: "Secret", kind: "private")

      {rooms, joined, false} = Chat.list_open_rooms(scope(rae))
      names = Enum.map(rooms, & &1.name)
      assert "Open One" in names
      refute "Secret" in names
      refute MapSet.member?(joined, open.id)

      assert {:ok, _} = Chat.join_room(scope(rae), open.id)
      assert {:ok, _} = Chat.join_room(scope(rae), open.id)
      {_rooms, joined, _} = Chat.list_open_rooms(scope(rae))
      assert MapSet.member?(joined, open.id)
      assert open.id in Enum.map(Chat.list_my_rooms(scope(rae)), & &1.id)

      assert {:ok, _} = Chat.leave_room(scope(rae), open.id)
      refute open.id in Enum.map(Chat.list_my_rooms(scope(rae)), & &1.id)

      # A private room cannot be joined from outside, and answers as if missing.
      assert {:error, :not_found} = Chat.join_room(scope(rae), private.id)
    end

    test "browse rooms pages its list", %{sam: sam} do
      for n <- 1..(Chat.rooms_page_size() + 1), do: room_fixture(sam, name: "Room #{1000 + n}")

      {first, _, true} = Chat.list_open_rooms(scope(sam), 1)
      {second, _, false} = Chat.list_open_rooms(scope(sam), 2)
      assert length(first) == Chat.rooms_page_size()
      assert length(second) >= 1
      assert MapSet.disjoint?(MapSet.new(first, & &1.id), MapSet.new(second, & &1.id))
    end

    test "a member of a private room adds another by name; anyone in it can leave",
         %{sam: sam, rae: rae, owner: owner} do
      room = room_fixture(sam, name: "Secret", kind: "private")
      addable = Chat.list_addable_members(scope(sam), room)
      assert rae.id in Enum.map(addable, & &1.id)
      refute sam.id in Enum.map(addable, & &1.id)

      # Someone outside cannot add, not even the owner.
      assert {:error, :not_found} = Chat.add_member(scope(owner), room.id, owner.id)
      assert Chat.list_addable_members(scope(rae), room) == []

      assert {:ok, _} = Chat.add_member(scope(sam), room.id, rae.id)
      assert {:ok, _} = Chat.get_room(scope(rae), room.slug)
      assert {:error, :no_member} = Chat.add_member(scope(rae), room.id, 999_999)
      assert {:error, :not_found} = Chat.add_member(scope(rae), room.id, "abc")

      assert {:ok, _} = Chat.leave_room(scope(rae), room.id)
      assert {:error, :not_found} = Chat.get_room(scope(rae), room.slug)
    end

    test "the landing room is the last viewed, else general", %{sam: sam} do
      assert %Room{slug: "general"} = Chat.landing_room(scope(sam))
      room = room_fixture(sam, name: "Mine")
      :ok = Chat.mark_viewed(scope(sam), room)
      assert %Room{slug: "mine"} = Chat.landing_room(scope(sam))
    end
  end

  describe "the access rule" do
    setup %{sam: sam} do
      room = room_fixture(sam, name: "Secret", kind: "private")
      message = message_fixture(sam, room)
      %{room: room, message: message}
    end

    test "a non-member gets the same answer as for a missing room, everywhere",
         %{rae: rae, owner: owner, room: room, message: message} do
      for outsider <- [rae, owner] do
        s = scope(outsider)
        assert Chat.get_room(s, room.slug) == Chat.get_room(s, "no-such-room")
        assert {:error, :not_found} = Chat.get_room(s, room.slug)
        assert {:error, :not_found} = Chat.get_room_by_id(s, room.id)
        assert {:error, :not_found} = Chat.list_messages(s, room)
        assert {:error, :not_found} = Chat.list_messages(s, room, before: message.id + 1)
        assert {:error, :not_found} = Chat.list_messages_after(s, room, 0)
        assert {:error, :not_found} = Chat.catch_up(s, room, 0)
        assert {:error, :not_found} = Chat.create_message(s, room, %{"body" => "hi"})
        assert {:error, :not_found} = Chat.get_message(s, message.id)
        assert {:error, :not_found} = Chat.update_message(s, message.id, %{"body" => "x"})
        assert {:error, :not_found} = Chat.delete_message(s, message.id)
        assert {:error, :not_found} = Chat.subscribe_room(s, room)
        assert {:error, :not_found} = Chat.rename_room(s, room.id, %{"name" => "x"})
        assert {:error, :not_found} = Chat.archive_room(s, room.id)
        assert {:error, :not_found} = Chat.leave_room(s, room.id)
        refute Chat.can_read?(s, room)
        refute Chat.can_post?(s, room)
        refute room.id in Enum.map(Chat.list_archived_rooms(s), & &1.id)
      end
    end

    test "a subscription is refused before it is made", %{rae: rae, room: room, sam: sam} do
      assert {:error, :not_found} = Chat.subscribe_room(scope(rae), room)
      message_fixture(sam, room, "after")
      refute_received {:message_created, _}
    end

    test "a deactivated member is refused everywhere", %{owner: owner, sam: sam, room: room} do
      {:ok, general} = Chat.get_room(scope(sam), "general")
      message = message_fixture(sam, general)
      {:ok, _} = Admin.deactivate_member(scope(owner), sam.id)

      # The scope still holds the member as they were; the database decides.
      s = scope(sam)

      for r <- [room, general] do
        assert {:error, :not_found} = Chat.get_room(s, r.slug)
        assert {:error, :not_found} = Chat.list_messages(s, r)
        assert {:error, :not_found} = Chat.create_message(s, r, %{"body" => "hi"})
        assert {:error, :not_found} = Chat.subscribe_room(s, r)
      end

      assert {:error, :not_found} = Chat.update_message(s, message.id, %{"body" => "x"})
      assert {:error, :not_found} = Chat.delete_message(s, message.id)
      assert {:error, :not_found} = Chat.create_room(s, %{"name" => "x", "kind" => "open"})
      assert Chat.list_my_rooms(s) == []

      # Their past messages stay.
      assert {:ok, [%Message{body: body}], _} = Chat.list_messages(scope(owner), general)
      assert body == message.body
    end

    test "an open room can be read before joining, but not posted in", %{rae: rae, sam: sam} do
      room = room_fixture(sam, name: "Open")
      assert {:ok, _} = Chat.get_room(scope(rae), room.slug)
      assert {:error, :not_joined} = Chat.create_message(scope(rae), room, %{"body" => "hi"})
    end
  end

  describe "messages" do
    setup %{sam: sam} do
      %{room: room_fixture(sam, name: "Talk")}
    end

    test "a message is saved, rendered once and then broadcast", %{sam: sam, room: room} do
      :ok = Chat.subscribe_room(scope(sam), room)
      {:ok, message} = Chat.create_message(scope(sam), room, %{"body" => "**hi** <b>x</b>"})

      assert message.body_html =~ "<strong>hi</strong>"
      assert message.body_html =~ "&lt;b&gt;"
      assert_received {:message_created, %Message{id: id, author: %{name: "Sam"}}}
      assert id == message.id
      assert Repo.get!(Message, id).body_html == message.body_html
    end

    test "blank, too long and unprintable bodies are refused with a reason", %{
      sam: sam,
      room: room
    } do
      for {body, reason} <- [
            {"", "Write something before sending."},
            {"   \n\t ", "Write something before sending."},
            {String.duplicate("a", 10_001),
             "This message is 10,001 characters. Shorten it to 10,000 or fewer and try again."},
            {"a\u0000b",
             "This message has characters that cannot be saved. Remove them and try again."},
            {<<0xFF, 0xFE>>,
             "This message has characters that cannot be saved. Remove them and try again."}
          ] do
        assert {:error, changeset} = Chat.create_message(scope(sam), room, %{"body" => body})
        assert errors_on(changeset).body == [reason]
      end

      assert {:error, changeset} = Chat.create_message(scope(sam), room, %{})
      assert errors_on(changeset).body == ["Write something before sending."]
      assert {:error, _} = Chat.create_message(scope(sam), room, %{"body" => %{"x" => 1}})

      assert {:ok, _} =
               Chat.create_message(scope(sam), room, %{"body" => String.duplicate("é", 10_000)})
    end

    test "only the author edits and deletes", %{sam: sam, rae: rae, room: room} do
      {:ok, _} = Chat.join_room(scope(rae), room.id)
      message = message_fixture(sam, room, "original")

      assert {:error, :not_found} = Chat.update_message(scope(rae), message.id, %{"body" => "x"})
      assert {:error, :not_found} = Chat.delete_message(scope(rae), message.id)
      assert Repo.get!(Message, message.id).body == "original"

      {:ok, edited} = Chat.update_message(scope(sam), message.id, %{"body" => "changed"})
      assert edited.body == "changed"
      assert edited.body_html =~ "changed"
      assert edited.edited_at

      {:ok, deleted} = Chat.delete_message(scope(sam), message.id)
      assert deleted.deleted_at
      stored = Repo.get!(Message, message.id)
      assert stored.body == nil
      assert stored.body_html == nil

      assert {:error, :not_found} = Chat.update_message(scope(sam), message.id, %{"body" => "x"})
      assert {:error, :not_found} = Chat.delete_message(scope(sam), message.id)
      assert {:error, :not_found} = Chat.update_message(scope(sam), "abc", %{"body" => "x"})
      assert {:error, :not_found} = Chat.delete_message(scope(sam), "1; DROP TABLE messages")
    end

    test "history pages by 50, oldest first, and catches up without gaps or repeats",
         %{sam: sam, room: room} do
      many_messages(sam, room, 120)

      {:ok, newest, true} = Chat.list_messages(scope(sam), room)
      assert length(newest) == 50
      assert List.last(newest).body == "Message number 120"

      {:ok, older, true} = Chat.list_messages(scope(sam), room, before: hd(newest).id)
      assert List.last(older).id < hd(newest).id
      {:ok, oldest, false} = Chat.list_messages(scope(sam), room, before: hd(older).id)
      assert length(oldest) == 20

      held = List.last(newest).id
      for n <- 1..3, do: message_fixture(sam, room, "missed #{n}")
      {:ok, caught, true} = Chat.catch_up(scope(sam), room, held)
      ids = Enum.map(caught, & &1.id)
      assert ids == Enum.sort(Enum.uniq(ids))
      assert Enum.take(Enum.map(caught, & &1.body), -3) == ["missed 1", "missed 2", "missed 3"]
      assert held in ids

      assert {:error, :bad_cursor} = Chat.list_messages(scope(sam), room, before: "x")
      assert {:ok, _, _} = Chat.catch_up(scope(sam), room, "x")
    end
  end
end
