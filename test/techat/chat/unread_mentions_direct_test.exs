defmodule Techat.Chat.UnreadMentionsDirectTest do
  use Techat.DataCase

  alias Techat.Chat
  alias Techat.Chat.{Mention, Room}
  alias Techat.Accounts.Scope

  setup do
    owner_fixture(%{"name" => "Olive Owner"})
    sam = member_fixture(%{"name" => "Sam Taylor"})
    rae = member_fixture(%{"name" => "Rae Lee"})
    {:ok, general} = Chat.get_room(Scope.for_member(sam), "general")
    %{sam: sam, rae: rae, general: general}
  end

  defp scope(member), do: Scope.for_member(member)

  describe "unread counts" do
    test "count someone else's messages after the last read, never your own",
         %{sam: sam, rae: rae, general: general} do
      message_fixture(sam, general, "one")
      message_fixture(sam, general, "two")
      message_fixture(rae, general, "mine")

      assert %{messages: 2, mentions: 0} = Chat.unread_counts(scope(rae))[general.id]
      assert Chat.unread_counts(scope(sam))[general.id] == %{messages: 1, mentions: 0}

      newest = message_fixture(sam, general, "three")
      assert :ok = Chat.mark_read(scope(rae), general, newest.id)
      assert Chat.unread_counts(scope(rae)) == %{}
      assert Chat.last_read_id(scope(rae), general) == newest.id
    end

    test "marking read never goes backwards or past the newest message",
         %{sam: sam, rae: rae, general: general} do
      first = message_fixture(sam, general, "one")
      second = message_fixture(sam, general, "two")

      :ok = Chat.mark_read(scope(rae), general, second.id)
      :ok = Chat.mark_read(scope(rae), general, first.id)
      assert Chat.last_read_id(scope(rae), general) == second.id

      :ok = Chat.mark_read(scope(rae), general, second.id + 1000)
      assert Chat.last_read_id(scope(rae), general) == second.id
    end

    test "joining a room starts with its history read", %{sam: sam, rae: rae} do
      room = room_fixture(sam, name: "Ops")
      message_fixture(sam, room, "before you came")
      {:ok, _} = Chat.join_room(scope(rae), room.id)
      refute Map.has_key?(Chat.unread_counts(scope(rae)), room.id)

      message_fixture(sam, room, "after")
      assert Chat.unread_counts(scope(rae))[room.id].messages == 1
    end

    test "a removed message no longer counts", %{sam: sam, rae: rae, general: general} do
      message = message_fixture(sam, general, "oops")
      assert Chat.unread_counts(scope(rae))[general.id].messages == 1
      {:ok, _} = Chat.delete_message(scope(sam), message.id)
      assert Chat.unread_counts(scope(rae)) == %{}
    end
  end

  describe "typing" do
    test "is limited across all of a member's windows", %{sam: sam, general: general} do
      for _ <- 1..10, do: assert(:ok = Chat.typing(scope(sam), general))
      assert {:error, :too_fast} = Chat.typing(scope(sam), general)
    end
  end

  describe "mentions" do
    test "@name of a room member is stored by id and counted", %{
      sam: sam,
      rae: rae,
      general: general
    } do
      message = message_fixture(sam, general, "Hi @rae lee, look")
      assert [%Mention{member_id: id}] = Repo.all(Mention)
      assert id == rae.id
      assert Chat.unread_counts(scope(rae))[general.id] == %{messages: 1, mentions: 1}
      assert message.body_html =~ ~s(data-mention="#{rae.id}">@Rae Lee</span>)
    end

    test "the longest name wins and a name must end at a word boundary",
         %{sam: sam, rae: rae, general: general} do
      short = member_fixture(%{"name" => "Sam"})
      message = message_fixture(rae, general, "@Sam Taylor and @Sam and @Samuel and x@Sam")

      ids = Repo.all(from m in Mention, select: m.member_id) |> Enum.sort()
      assert ids == Enum.sort([sam.id, short.id])
      assert message.body_html =~ "@Samuel"
      assert message.body_html =~ "x@Sam"
    end

    test "names with Markdown or HTML characters can be mentioned; the longer name wins",
         %{sam: sam, general: general} do
      names = [
        "Sam *Star*",
        "a_b_c",
        "Tick `x`",
        "[Bracket",
        "<Lt>",
        "Tom & Jerry",
        "Sam *Star* Two"
      ]

      members = for name <- names, into: %{}, do: {name, member_fixture(%{"name" => name})}

      body =
        "@Sam *Star*, @a_b_c, @Tick `x`, @[Bracket, @<Lt>, @Tom & Jerry and @Sam *Star* Two."

      message = message_fixture(sam, general, body)
      ids = Repo.all(from m in Mention, select: m.member_id) |> Enum.sort()
      assert ids == members |> Map.values() |> Enum.map(& &1.id) |> Enum.sort()

      html = Techat.Chat.Mentions.html(Repo.preload(message, mentions: :member))
      assert html =~ ">@Sam *Star*</span>,"
      assert html =~ ">@Sam *Star* Two</span>."
      assert html =~ ">@Tick `x`</span>"
      assert html =~ ">@&lt;Lt&gt;</span>"
      assert html =~ ">@Tom &amp; Jerry</span>"
      refute html =~ "<em>"
    end

    test "a mention in a code span, a code block or a link address resolves to nothing",
         %{sam: sam, general: general} do
      member_fixture(%{"name" => "Sam *Star*"})
      member_fixture(%{"name" => "Zed"})

      message =
        message_fixture(
          sam,
          general,
          "`@Sam *Star*`\n\n```\n@Sam *Star*\n```\n\nhttps://example.com/@Zed " <>
            "and [docs](https://example.com/x?who=@Zed)"
        )

      assert Repo.all(Mention) == []
      assert message.body_html =~ "<code>@Sam *Star*</code>"
      refute message.body_html =~ ~r/[\x{E000}\x{E001}]/u
    end

    test "a mention in a code block's info string breaks no tag and notifies nobody",
         %{sam: sam, general: general} do
      bob = member_fixture(%{"name" => "Bob"})

      for fence <- ["```", "~~~"], info <- ["@Bob", "elixir @Bob", "@Bob @Bob"] do
        message = message_fixture(sam, general, "#{fence}#{info}\ncode\n#{fence}")

        assert Repo.all(Mention) == []
        refute message.body_html =~ "mention\""
        refute message.body_html =~ ~r/[\x{E000}\x{E001}]/u
        assert message.body_html =~ ~r{\A<pre><code[^<>]*>code\n</code></pre>\s*\z}
      end

      # Only there: outside the block it still mentions.
      message_fixture(sam, general, "```@Bob\ncode\n```\n\nhi @Bob")
      assert [%{member_id: id}] = Repo.all(Mention)
      assert id == bob.id
    end

    test "any member of a big room can be mentioned by exact name", %{sam: sam, general: general} do
      now = DateTime.utc_now(:second)

      rows =
        for n <- 1..520,
            do: %{
              name: "Bulk #{n}",
              email: "bulk#{n}@example.com",
              kind: "person",
              role: "member",
              hashed_password: "not used",
              inserted_at: now,
              updated_at: now
            }

      {_, ids} = Repo.insert_all(Techat.Accounts.Member, rows, returning: [:id])
      ids = Enum.map(ids, & &1.id)

      Repo.insert_all(
        Techat.Chat.Membership,
        for(
          id <- ids,
          do: %{room_id: general.id, member_id: id, inserted_at: now, updated_at: now}
        )
      )

      message_fixture(sam, general, "@Bulk 520 and @bulk 1")
      mentioned = Repo.all(from m in Mention, select: m.member_id) |> Enum.sort()
      assert mentioned == Enum.sort([List.last(ids), hd(ids)])
    end

    test "one message makes at most 50 mentions, in one pass, and says so",
         %{sam: sam, general: general} do
      for n <- 1..200, do: member_fixture(%{"name" => "P#{n}"})
      p = member_fixture(%{"name" => "P"})

      body = String.duplicate("@P ", 3_000)
      {:ok, message} = Chat.create_message(scope(sam), general, %{"body" => body})
      assert message.mentions_capped
      assert [%Mention{member_id: id}] = Repo.all(Mention)
      assert id == p.id

      distinct = Enum.map_join(1..60, " ", &"@P#{&1}")
      {:ok, message} = Chat.update_message(scope(sam), message.id, %{"body" => distinct})
      assert message.mentions_capped
      assert Repo.aggregate(Mention, :count) == 50
    end

    test "edits count against the post rate", %{sam: sam, general: general} do
      message = message_fixture(sam, general, "first")
      old = Application.get_env(:techat, Techat.Chat.PostLimiter)
      Application.put_env(:techat, Techat.Chat.PostLimiter, per_member: 3)
      on_exit(fn -> Application.put_env(:techat, Techat.Chat.PostLimiter, old) end)
      Techat.Chat.PostLimiter.reset()

      for n <- 1..3,
          do: assert({:ok, _} = Chat.update_message(scope(sam), message.id, %{"body" => "e#{n}"}))

      assert {:error, :too_fast} = Chat.update_message(scope(sam), message.id, %{"body" => "e4"})
    end

    test "you never mention yourself", %{sam: sam, general: general} do
      message = message_fixture(sam, general, "note to @Sam Taylor")
      assert Repo.all(Mention) == []
      refute message.body_html =~ "mention"
      assert {:ok, [], false} = Chat.list_mentions(scope(sam))
      assert Chat.unread_counts(scope(sam)) == %{}
    end

    test "a deactivated member is not in the member list or completion, and is not mentioned",
         %{sam: sam, rae: rae, general: general} do
      Repo.update_all(from(m in Techat.Accounts.Member, where: m.id == ^rae.id),
        set: [deactivated_at: DateTime.utc_now(:second)]
      )

      refute Enum.any?(Chat.list_room_members(scope(sam), general), &(&1.id == rae.id))
      assert Chat.search_room_members(scope(sam), general, "Rae") == []
      message_fixture(sam, general, "@Rae Lee?")
      assert Repo.all(Mention) == []
    end

    test "completion search is by prefix, case-insensitive, with % and _ taken literally",
         %{sam: sam, general: general} do
      member_fixture(%{"name" => "100% Tom"})
      member_fixture(%{"name" => "1000 Tom"})
      member_fixture(%{"name" => "a_b"})
      member_fixture(%{"name" => "axb"})

      names = fn q -> Chat.search_room_members(scope(sam), general, q) |> Enum.map(& &1.name) end
      assert names.("100%") == ["100% Tom"]
      assert names.("a_") == ["a_b"]
      assert names.("RAE") == ["Rae Lee"]
      assert names.("Sam") == []
      assert names.(String.duplicate("x", 81)) == []
      assert Chat.search_room_members(scope(sam), general, %{}) == []
    end

    test "a mention in code is text", %{sam: sam, general: general} do
      message_fixture(sam, general, "`@Rae Lee` and\n\n```\n@Rae Lee\n```")
      assert Repo.all(Mention) == []
    end

    test "someone not in the room is mentioned by nobody", %{sam: sam, rae: rae} do
      room = room_fixture(sam, name: "Quiet", kind: "private")
      message = message_fixture(sam, room, "Hello @Rae Lee")
      assert Repo.all(Mention) == []
      refute message.body_html =~ "mention"
      assert Chat.unread_counts(scope(rae)) == %{}
    end

    test "text shaped like a mention mentions nobody", %{sam: sam, rae: rae, general: general} do
      forged = [
        ~s(<span class="mention" data-mention="#{rae.id}">hi</span>),
        "\u{E000}#{rae.id}\u{E001}",
        "[@x](mention:#{rae.id})"
      ]

      for body <- forged do
        message = message_fixture(sam, general, body)
        refute message.body_html =~ ~s(<span class="mention"), "#{inspect(body)} made a mention"
        refute Techat.Chat.Mentions.html(message) =~ ~s(<span class="mention")
      end

      assert Repo.all(Mention) == []
    end

    test "an edit replaces the mentions; an edit that keeps the body keeps them",
         %{sam: sam, rae: rae, general: general} do
      message = message_fixture(sam, general, "plain")
      {:ok, _} = Chat.update_message(scope(sam), message.id, %{"body" => "now @Rae Lee"})
      assert [%Mention{member_id: id}] = Repo.all(Mention)
      assert id == rae.id

      {:ok, _} = Chat.update_message(scope(sam), message.id, %{"body" => "now @Rae Lee"})
      assert length(Repo.all(Mention)) == 1

      {:ok, _} = Chat.update_message(scope(sam), message.id, %{"body" => "never mind"})
      assert Repo.all(Mention) == []
    end

    test "a renamed member's old mentions show the new name",
         %{sam: sam, rae: rae, general: general} do
      message = message_fixture(sam, general, "ping @Rae Lee")
      {:ok, _} = Techat.Accounts.update_name(scope(rae), %{"name" => "Rae <Ward>"})
      {:ok, message} = Chat.get_message(scope(sam), message.id)

      html = Techat.Chat.Mentions.html(message)
      assert html =~ "@Rae &lt;Ward&gt;</span>"
      refute html =~ "Rae Lee"
    end

    test "the mentions list is newest first, paged, and only from rooms you still belong to",
         %{sam: sam, rae: rae, general: general} do
      room = room_fixture(sam, name: "Side")
      {:ok, _} = Chat.join_room(scope(rae), room.id)
      in_side = message_fixture(sam, room, "@Rae Lee side")
      first = message_fixture(sam, general, "@Rae Lee one")
      second = message_fixture(sam, general, "@Rae Lee two")

      assert ids(Chat.list_mentions(scope(rae))) == [second.id, first.id, in_side.id]

      {:ok, _} = Chat.leave_room(scope(rae), room.id)
      assert ids(Chat.list_mentions(scope(rae))) == [second.id, first.id]
      assert ids(Chat.list_mentions(scope(rae), before: second.id)) == [first.id]
      assert {:error, :bad_cursor} = Chat.list_mentions(scope(rae), before: "nope")
    end
  end

  defp ids({:ok, messages, false}), do: Enum.map(messages, & &1.id)

  describe "direct messages" do
    test "starting twice with the same people reopens the same conversation",
         %{sam: sam, rae: rae} do
      {:ok, room} = Chat.start_direct(scope(sam), [rae.id])
      assert room.kind == "direct"
      assert {:ok, ^room} = Chat.start_direct(scope(rae), [Integer.to_string(sam.id)])
      assert {:ok, ^room} = Chat.start_direct(scope(sam), [rae.id, rae.id, sam.id])
      assert Repo.aggregate(from(r in Room, where: r.kind == "direct"), :count) == 1
    end

    test "two to eight people; a ninth, nobody, or a stranger is refused", %{sam: sam} do
      others = for n <- 1..8, do: member_fixture(%{"name" => "Person #{n}"})
      ids = Enum.map(others, & &1.id)

      assert {:error, :too_many} = Chat.start_direct(scope(sam), ids)
      assert {:ok, _} = Chat.start_direct(scope(sam), Enum.take(ids, 7))
      assert {:error, :no_members} = Chat.start_direct(scope(sam), [])
      assert {:error, :no_members} = Chat.start_direct(scope(sam), [sam.id])
      assert {:error, :no_member} = Chat.start_direct(scope(sam), [999_999])
      assert {:error, :no_member} = Chat.start_direct(scope(sam), ["x"])
      assert {:error, :no_member} = Chat.start_direct(scope(sam), [%{}])
    end

    test "only its members can read it, list it or hear it", %{sam: sam, rae: rae} do
      third = member_fixture(%{"name" => "Third"})
      {:ok, room} = Chat.start_direct(scope(sam), [rae.id])
      message_fixture(sam, room, "between us")

      assert {:error, :not_found} = Chat.get_room(scope(third), room.slug)
      assert {:error, :not_found} = Chat.list_messages(scope(third), room)
      assert {:error, :not_found} = Chat.subscribe_room(scope(third), room)
      assert {:error, :not_found} = Chat.subscribe_typing(scope(third), room)
      assert Chat.subscribe_activity(scope(third), [room.id]) == []
      assert Chat.list_my_direct(scope(third)) == []
      assert [%Room{id: id}] = Chat.list_my_direct(scope(rae))
      assert id == room.id

      # Never in "Browse rooms" or the rooms list, never joined, left or added to.
      {rooms, _, _} = Chat.list_open_rooms(scope(third))
      refute Enum.any?(rooms, &(&1.id == room.id))
      refute Enum.any?(Chat.list_my_rooms(scope(sam)), &(&1.id == room.id))
      assert {:error, _} = Chat.join_room(scope(third), room.id)
      assert {:error, :direct} = Chat.leave_room(scope(rae), room.id)
      assert {:error, _} = Chat.add_member(scope(sam), room.id, third.id)
      refute Chat.can_manage?(scope(sam), room)
    end

    test "starting direct messages in a loop is limited; a long list is refused unread",
         %{sam: sam, rae: rae} do
      for _ <- 1..20, do: assert({:ok, _} = Chat.start_direct(scope(sam), [rae.id]))
      assert {:error, :too_fast} = Chat.start_direct(scope(sam), [rae.id])
      # Another member has a count of their own.
      assert {:ok, _} = Chat.start_direct(scope(rae), [sam.id])

      Techat.Chat.ActionLimiter.reset()
      assert {:error, :too_many} = Chat.start_direct(scope(sam), List.duplicate("x", 17))
    end

    test "a direct message is never subject to the last-member rule, and nobody leaves it",
         %{sam: sam, rae: rae} do
      {:ok, room} = Chat.start_direct(scope(sam), [rae.id])
      # Even with the other member deactivated, it is not a room you leave.
      Repo.update_all(from(m in Techat.Accounts.Member, where: m.id == ^rae.id),
        set: [deactivated_at: DateTime.utc_now(:second)]
      )

      assert {:error, :direct} = Chat.leave_room(scope(sam), room.id)
      assert Chat.member?(scope(sam), room)
    end

    test "it is labelled with the other members' names", %{sam: sam, rae: rae} do
      lee = member_fixture(%{"name" => "Ann Lee"})
      {:ok, room} = Chat.start_direct(scope(sam), [rae.id, lee.id])
      assert Chat.room_label(scope(sam), room) == {:ok, "Ann Lee, Rae Lee"}
      assert Chat.room_label(scope(rae), room) == {:ok, "Ann Lee, Sam Taylor"}
    end

    test "its label, and every list of names or counts, is refused to an outsider",
         %{sam: sam, rae: rae} do
      third = member_fixture(%{"name" => "Third"})
      {:ok, room} = Chat.start_direct(scope(sam), [rae.id])
      message_fixture(sam, room, "@Rae Lee hi")

      assert Chat.room_label(scope(third), room) == {:error, :not_found}
      assert Chat.list_room_members(scope(third), room) == []
      assert Chat.search_room_members(scope(third), room, "R") == []
      assert Chat.read_marker(scope(third), room, 0) == {:error, :not_found}
      assert Chat.unread_counts(scope(third)) == %{}
      assert {:ok, [], false} = Chat.list_mentions(scope(third))
      assert {:error, :not_found} = Chat.subscribe_typing(scope(third), room)
      assert {:error, _} = Chat.typing(scope(third), room)
    end
  end
end
