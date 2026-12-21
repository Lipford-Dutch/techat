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

      {:ok, owner} = Techat.Accounts.create_first_owner(valid_member_attributes(), :local)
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

  describe "limits on what is typed" do
    setup %{sam: sam} do
      %{room: room_fixture(sam, name: "Limits")}
    end

    # "a" under a million combining accents is one character and 2 MB.
    defp heavy_char(marks), do: "a" <> String.duplicate("\u0301", marks)

    test "a message is capped in bytes as well as characters", %{sam: sam, room: room} do
      assert String.length(heavy_char(1_000_000)) == 1

      assert {:error, changeset} =
               Chat.create_message(scope(sam), room, %{"body" => heavy_char(1_000_000)})

      assert errors_on(changeset).body == [
               "This message is too large to save (over 40,000 bytes). Shorten it and try again."
             ]

      assert {:ok, _} =
               Chat.create_message(scope(sam), room, %{"body" => heavy_char(19_000)})

      message = message_fixture(sam, room, "short")

      assert {:error, _} =
               Chat.update_message(scope(sam), message.id, %{"body" => heavy_char(30_000)})
    end

    test "room and member names are capped in bytes", %{sam: sam, room: room} do
      message = "This name is too long to save. Use fewer or simpler characters."
      name = heavy_char(400)

      assert {:error, changeset} =
               Chat.create_room(scope(sam), %{"name" => name, "kind" => "open"})

      assert message in errors_on(changeset).name
      assert {:error, changeset} = Chat.rename_room(scope(sam), room.id, %{"name" => name})
      assert message in errors_on(changeset).name
      assert {:error, changeset} = Techat.Accounts.update_name(scope(sam), %{"name" => name})
      assert message in errors_on(changeset).name
    end

    test "an email and a password are capped in bytes", %{owner: owner} do
      {:ok, _invite, token} = Invites.create_invite(scope(owner))

      attrs =
        valid_member_attributes(%{
          "email" => heavy_char(400) <> "@example.com",
          "password" => String.duplicate("é", 150)
        })

      assert {:error, changeset} = Invites.accept_invite(token, attrs)
      assert "This email is too long to save. Use a shorter one." in errors_on(changeset).email

      assert "This password is too long to save. Use fewer or simpler characters." in errors_on(
               changeset
             ).password

      # A huge current password is refused without hashing it.
      refute Techat.Accounts.Member.valid_password?(owner, String.duplicate("x", 1_000_000))
    end

    test "a body of only blank-looking characters is refused as blank", %{sam: sam, room: room} do
      for body <- [
            "\u200B\u200B\u200B",
            "\u2800\u2800",
            "\u3164",
            "\u3000 \u00A0\uFEFF\u2060",
            "\u0301\u0301"
          ] do
        assert {:error, changeset} = Chat.create_message(scope(sam), room, %{"body" => body})
        assert errors_on(changeset).body == ["Write something before sending."], inspect(body)
      end

      assert {:ok, _} = Chat.create_message(scope(sam), room, %{"body" => "\u3164 ok"})
      assert {:ok, _} = Chat.create_message(scope(sam), room, %{"body" => "?"})
      assert {:ok, _} = Chat.create_message(scope(sam), room, %{"body" => "🚀"})
    end

    test "a name of only filler characters is refused", %{sam: sam} do
      assert {:error, changeset} =
               Chat.create_room(scope(sam), %{"name" => "\u3164\u2800", "kind" => "open"})

      assert errors_on(changeset).name == ["Use at least one letter, digit or emoji."]
    end

    test "too much nested formatting is refused before or after rendering",
         %{sam: sam, room: room} do
      too_nested = "This message has too much nested formatting. Simplify it and send again."

      # Deep quotes are caught before rendering.
      assert {:error, changeset} =
               Chat.create_message(scope(sam), room, %{"body" => String.duplicate(">", 10_000)})

      assert errors_on(changeset).body == [too_nested]

      # Within the depth limit, but the HTML would pass 200,000 bytes.
      line = String.duplicate(">", 50) <> "a\n\nb\n\n"
      body = String.duplicate(line, div(10_000, byte_size(line)))
      assert String.length(body) <= 10_000
      assert {:error, changeset} = Chat.create_message(scope(sam), room, %{"body" => body})
      assert errors_on(changeset).body == [too_nested]

      # Ordinary nesting is fine.
      assert {:ok, _} =
               Chat.create_message(scope(sam), room, %{"body" => ">>> deep\n\n- a\n  - b"})
    end
  end

  describe "how fast a member posts" do
    setup %{sam: sam} do
      Application.put_env(:techat, Techat.Chat.PostLimiter, per_member: 3, window_seconds: 10)

      on_exit(fn ->
        Application.put_env(:techat, Techat.Chat.PostLimiter, per_member: 1_000_000)
      end)

      %{room: room_fixture(sam, name: "Fast")}
    end

    test "past the limit a post is refused and not saved; others still post",
         %{sam: sam, rae: rae, room: room} do
      {:ok, _} = Chat.join_room(scope(rae), room.id)

      for n <- 1..3,
          do: assert({:ok, _} = Chat.create_message(scope(sam), room, %{"body" => "#{n}"}))

      assert {:error, :too_fast} = Chat.create_message(scope(sam), room, %{"body" => "4"})
      assert {:error, :too_fast} = Chat.create_message(scope(sam), room, %{"body" => "5"})
      refute Repo.get_by(Message, body: "4")

      # A refused or invalid post does not use up the allowance of others.
      assert {:ok, _} = Chat.create_message(scope(rae), room, %{"body" => "rae"})
    end

    test "posts sent at once cannot pass the limit together", %{sam: sam, room: room} do
      results =
        1..10
        |> Enum.map(fn n ->
          Task.async(fn -> Chat.create_message(scope(sam), room, %{"body" => "#{n}"}) end)
        end)
        |> Enum.map(&Task.await/1)

      assert Enum.count(results, &match?({:ok, _}, &1)) == 3
      assert Enum.count(results, &(&1 == {:error, :too_fast})) == 7
    end

    test "a blank post is refused for being blank and does not count", %{sam: sam, room: room} do
      for _ <- 1..5,
          do:
            assert(
              {:error, %Ecto.Changeset{}} =
                Chat.create_message(scope(sam), room, %{"body" => " "})
            )

      assert {:ok, _} = Chat.create_message(scope(sam), room, %{"body" => "real"})
    end
  end

  describe "the last member of a private room" do
    test "cannot leave, and is told to archive instead", %{sam: sam} do
      room = room_fixture(sam, name: "Solo", kind: "private")
      assert {:error, :last_member} = Chat.leave_room(scope(sam), room.id)
      assert Chat.member?(scope(sam), room)
      assert {:ok, _} = Chat.archive_room(scope(sam), room.id)

      # An open room can always be left; it stays reachable.
      open = room_fixture(sam, name: "Open solo")
      assert {:ok, _} = Chat.leave_room(scope(sam), open.id)
    end

    test "a deactivated member does not count as someone left in the room",
         %{owner: owner, sam: sam, rae: rae} do
      room = room_fixture(sam, name: "Pair", kind: "private")
      {:ok, _} = Chat.add_member(scope(sam), room.id, rae.id)
      {:ok, _} = Admin.deactivate_member(scope(owner), rae.id)
      assert {:error, :last_member} = Chat.leave_room(scope(sam), room.id)
    end

    test "of two last members leaving at once, one is refused", %{sam: sam, rae: rae} do
      room = room_fixture(sam, name: "Pair", kind: "private")
      {:ok, _} = Chat.add_member(scope(sam), room.id, rae.id)

      results =
        [sam, rae]
        |> Enum.map(fn member ->
          Task.async(fn -> Chat.leave_room(scope(member), room.id) end)
        end)
        |> Enum.map(&Task.await/1)

      assert Enum.count(results, &match?({:ok, _}, &1)) == 1
      assert Enum.count(results, &(&1 == {:error, :last_member})) == 1
      assert Repo.aggregate(Techat.Chat.Membership |> where(room_id: ^room.id), :count) == 1
    end
  end
end
