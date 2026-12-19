defmodule Techat.Chat.ThreadsTest do
  use Techat.DataCase

  alias Techat.Chat
  alias Techat.Chat.{Message, ThreadFollow}
  alias Techat.Accounts.Scope

  defp scope(member), do: Scope.for_member(member)

  defp reply(member, room, parent, body \\ "A reply", extra \\ %{}) do
    Chat.create_message(
      scope(member),
      room,
      Map.merge(%{"body" => body, "parent_id" => to_string(parent.id)}, extra)
    )
  end

  setup do
    owner = owner_fixture(%{"name" => "Olive Owner"})
    sam = member_fixture(%{"name" => "Sam"})
    rae = member_fixture(%{"name" => "Rae"})
    {:ok, general} = Chat.get_room(scope(sam), "general")
    %{owner: owner, sam: sam, rae: rae, general: general}
  end

  describe "replies" do
    test "a reply is kept under its parent and out of the room's list",
         %{sam: sam, rae: rae, general: general} do
      parent = message_fixture(sam, general, "Question")
      {:ok, r} = reply(rae, general, parent, "Answer")

      assert r.parent_id == parent.id
      {:ok, messages, false} = Chat.list_messages(scope(sam), general)
      assert Enum.map(messages, & &1.id) == [parent.id]

      {:ok, [got], false} = Chat.list_replies(scope(sam), parent)
      assert got.id == r.id

      parent = Repo.get!(Message, parent.id)
      assert parent.reply_count == 1
      assert parent.last_replier_id == rae.id
      assert parent.last_reply_at == r.inserted_at
    end

    test "a reply to a reply is attached to the top parent", %{
      sam: sam,
      rae: rae,
      general: general
    } do
      parent = message_fixture(sam, general)
      {:ok, first} = reply(rae, general, parent)
      {:ok, second} = reply(sam, general, first)

      assert second.parent_id == parent.id
      assert Repo.get!(Message, parent.id).reply_count == 2
      assert {:ok, %{id: id}} = Chat.get_thread(scope(sam), general, first.id)
      assert id == parent.id
    end

    test "a parent in another room is refused", %{sam: sam, general: general} do
      other = room_fixture(sam)
      elsewhere = message_fixture(sam, other)

      assert {:error, :not_found} = reply(sam, general, elsewhere)
      assert {:error, :not_found} = Chat.get_thread(scope(sam), general, elsewhere.id)
      assert Repo.get!(Message, elsewhere.id).reply_count == 0
    end

    test "a bad parent id or body is refused, and nothing is counted",
         %{sam: sam, general: general} do
      parent = message_fixture(sam, general)

      for bad <- ["abc", "-1", "0", "99999999", "1.5"] do
        assert {:error, :not_found} =
                 Chat.create_message(scope(sam), general, %{"body" => "x", "parent_id" => bad})
      end

      assert {:error, %Ecto.Changeset{}} = reply(sam, general, parent, "   ")
      assert Repo.get!(Message, parent.id).reply_count == 0
    end

    test "a non-member of a private room cannot read, reply to or follow its threads",
         %{sam: sam, rae: rae} do
      private = room_fixture(sam, kind: "private")
      parent = message_fixture(sam, private)
      {:ok, _} = reply(sam, private, parent)

      assert {:error, :not_found} = Chat.get_thread(scope(rae), private, parent.id)
      assert {:error, :not_found} = Chat.list_replies(scope(rae), parent)
      assert {:error, :not_found} = reply(rae, private, parent)
      assert {:error, :not_found} = Chat.follow_thread(scope(rae), parent.id)
      assert {:error, :not_found} = Chat.subscribe_room(scope(rae), private)
      assert Repo.get!(Message, parent.id).reply_count == 1
    end

    test "also sent to the room: one row shown in both places",
         %{sam: sam, rae: rae, general: general} do
      parent = message_fixture(sam, general)
      {:ok, r} = reply(rae, general, parent, "Both", %{"also_in_room" => "true"})

      assert r.also_in_room
      {:ok, messages, _} = Chat.list_messages(scope(sam), general)
      assert Enum.map(messages, & &1.id) == [parent.id, r.id]
      {:ok, [threaded], _} = Chat.list_replies(scope(sam), parent)
      assert threaded.id == r.id
      assert Repo.aggregate(from(m in Message, where: m.body == "Both"), :count) == 1
    end

    test "two replies at the same moment leave the count right", %{
      sam: sam,
      rae: rae,
      general: general
    } do
      parent = message_fixture(sam, general)

      [sam, rae, sam, rae, sam, rae, sam, rae]
      |> Enum.map(fn member -> Task.async(fn -> reply(member, general, parent) end) end)
      |> Enum.each(fn task -> assert {:ok, _} = Task.await(task) end)

      assert Repo.get!(Message, parent.id).reply_count == 8
    end

    test "removing a parent keeps its replies and the thread", %{
      sam: sam,
      rae: rae,
      general: general
    } do
      parent = message_fixture(sam, general)
      {:ok, r} = reply(rae, general, parent)
      {:ok, _} = Chat.delete_message(scope(sam), parent.id)

      {:ok, thread} = Chat.get_thread(scope(rae), general, parent.id)
      assert Message.deleted?(thread)
      {:ok, [kept], _} = Chat.list_replies(scope(rae), thread)
      assert kept.id == r.id
      assert {:ok, _} = reply(rae, general, parent)
    end

    test "removing a reply takes it out of the count and the latest reply",
         %{sam: sam, rae: rae, general: general} do
      parent = message_fixture(sam, general)
      {:ok, first} = reply(sam, general, parent)
      {:ok, last} = reply(rae, general, parent)

      {:ok, _} = Chat.delete_message(scope(rae), last.id)
      p = Repo.get!(Message, parent.id)
      assert {p.reply_count, p.last_replier_id, p.last_reply_at} == {1, sam.id, first.inserted_at}

      {:ok, _} = Chat.delete_message(scope(sam), first.id)
      p = Repo.get!(Message, parent.id)
      assert {p.reply_count, p.last_replier_id, p.last_reply_at} == {0, nil, nil}

      # Both stay in the thread, removed, and a new reply counts from there.
      assert {:ok, [_, _], false} = Chat.list_replies(scope(sam), parent)
      {:ok, _} = reply(rae, general, parent)
      assert Repo.get!(Message, parent.id).reply_count == 1
    end

    test "replies and removals at the same moment leave the count right",
         %{sam: sam, rae: rae, general: general} do
      parent = message_fixture(sam, general)
      doomed = for _ <- 1..4, do: elem(reply(sam, general, parent), 1)

      removals = Enum.map(doomed, fn r -> fn -> Chat.delete_message(scope(sam), r.id) end end)
      replies = for _ <- 1..4, do: fn -> reply(rae, general, parent) end

      (removals ++ replies)
      |> Enum.shuffle()
      |> Enum.map(&Task.async/1)
      |> Enum.each(fn task -> assert {:ok, _} = Task.await(task) end)

      p = Repo.get!(Message, parent.id)
      assert p.reply_count == 4
      assert p.last_replier_id == rae.id
    end

    test "a reply passes the body rules and the post limit", %{sam: sam, general: general} do
      parent = message_fixture(sam, general)

      assert {:error, %Ecto.Changeset{}} = reply(sam, general, parent, "\u2800\u3164\u200B")

      assert {:error, %Ecto.Changeset{}} =
               reply(sam, general, parent, String.duplicate(">", 60) <> " x")

      Application.put_env(:techat, Techat.Chat.PostLimiter, per_member: 2, window_seconds: 10)

      on_exit(fn ->
        Application.put_env(:techat, Techat.Chat.PostLimiter, per_member: 1_000_000)
      end)

      # The parent was the first post; one reply more is allowed.
      assert {:ok, _} = reply(sam, general, parent)
      assert {:error, :too_fast} = reply(sam, general, parent)
      assert Repo.get!(Message, parent.id).reply_count == 1
    end

    test "a reply is edited and removed like any message", %{sam: sam, rae: rae, general: general} do
      parent = message_fixture(sam, general)
      {:ok, r} = reply(rae, general, parent)
      Chat.subscribe_room(scope(sam), general)

      {:ok, _} = Chat.update_message(scope(rae), r.id, %{"body" => "Changed"})
      assert_receive {:reply_updated, %{id: id}} when id == r.id
      refute_received {:message_updated, _}
      assert {:error, :not_found} = Chat.update_message(scope(sam), r.id, %{"body" => "No"})

      {:ok, _} = Chat.delete_message(scope(rae), r.id)
      assert_receive {:reply_deleted, _}
    end
  end

  describe "following and unread" do
    test "unread rises for a follower, never for their own reply, and clears on read",
         %{sam: sam, rae: rae, general: general} do
      parent = message_fixture(sam, general)
      {:ok, _} = reply(rae, general, parent)

      {:ok, _} = Chat.set_notification_level(scope(sam), general, "mentions")
      assert Chat.unread_thread_count(scope(sam)) == 0

      {:ok, _} =
        Chat.create_message(scope(rae), general, %{
          "body" => "@#{sam.name} look",
          "parent_id" => parent.id
        })

      assert Chat.unread_thread_count(scope(sam)) == 1
      {:ok, _} = Chat.set_notification_level(scope(sam), general, "muted")
      assert Chat.unread_thread_count(scope(sam)) == 0
      {:ok, _} = Chat.set_notification_level(scope(sam), general, "all")

      # Sam started it and follows; Rae posted and has read up to her reply.
      assert Chat.unread_thread_count(scope(sam)) == 1
      assert Chat.unread_thread_count(scope(rae)) == 0

      {:ok, thread} = Chat.get_thread(scope(sam), general, parent.id)
      :ok = Chat.mark_thread_read(scope(sam), thread)
      assert Chat.unread_thread_count(scope(sam)) == 0

      {:ok, _} = reply(sam, general, parent)
      assert Chat.unread_thread_count(scope(sam)) == 0
      assert Chat.unread_thread_count(scope(rae)) == 1
    end

    test "stopping following removes the thread and a new reply does not bring it back",
         %{sam: sam, rae: rae, general: general} do
      parent = message_fixture(sam, general)
      {:ok, _} = reply(rae, general, parent)
      assert {[%{unread?: true}], false} = Chat.list_followed_threads(scope(sam))

      :ok = Chat.unfollow_thread(scope(sam), parent.id)
      assert {[], false} = Chat.list_followed_threads(scope(sam))
      {:ok, _} = reply(rae, general, parent)
      assert Chat.unread_thread_count(scope(sam)) == 0

      :ok = Chat.follow_thread(scope(sam), parent.id)
      assert Chat.unread_thread_count(scope(sam)) == 1
    end

    test "follow_thread makes a member follow a thread they have not posted in",
         %{sam: sam, rae: rae, general: general} do
      parent = message_fixture(sam, general)
      {:ok, _} = reply(sam, general, parent)
      refute Repo.get_by(ThreadFollow, member_id: rae.id)

      :ok = Chat.follow_thread(scope(rae), parent.id)
      assert Chat.following?(scope(rae), parent)
      assert Chat.unread_thread_count(scope(rae)) == 1
    end

    test "threads with unread replies come first, then newest activity",
         %{sam: sam, rae: rae, general: general} do
      [a, b, c] = for body <- ~w(a b c), do: message_fixture(sam, general, body)
      for p <- [a, b, c], do: {:ok, _} = reply(sam, general, p)
      {:ok, _} = reply(rae, general, a)

      {threads, false} = Chat.list_followed_threads(scope(sam))
      assert Enum.map(threads, & &1.parent.id) == [a.id, c.id, b.id]
      assert Enum.map(threads, & &1.unread?) == [true, false, false]
    end

    test "a member's own reply marks the thread read up to it",
         %{sam: sam, rae: rae, general: general} do
      parent = message_fixture(sam, general)
      {:ok, _} = reply(rae, general, parent)
      {:ok, _} = reply(rae, general, parent)
      assert Chat.unread_thread_count(scope(sam)) == 1

      # Sam answers without opening the thread (as an agent through the API would).
      {:ok, mine} = reply(sam, general, parent)
      assert Chat.unread_thread_count(scope(sam)) == 0
      assert Repo.get_by!(ThreadFollow, member_id: sam.id).last_read_reply_id == mine.id

      {:ok, _} = reply(rae, general, parent)
      assert Chat.unread_thread_count(scope(sam)) == 1
    end

    test "leaving an open room hides its threads; rejoining brings them back",
         %{sam: sam, rae: rae} do
      room = room_fixture(rae)
      {:ok, _} = Chat.join_room(scope(sam), room.id)
      parent = message_fixture(sam, room)
      {:ok, _} = reply(rae, room, parent)
      assert Chat.unread_thread_count(scope(sam)) == 1

      {:ok, _} = Chat.leave_room(scope(sam), room.id)
      assert Chat.unread_thread_count(scope(sam)) == 0
      assert {[], false} = Chat.list_followed_threads(scope(sam))

      {:ok, _} = Chat.join_room(scope(sam), room.id)
      assert Chat.unread_thread_count(scope(sam)) == 1
      assert {[%{unread?: true}], false} = Chat.list_followed_threads(scope(sam))
    end

    test "a thread in an archived room stays listed but never counts as unread",
         %{sam: sam, rae: rae} do
      room = room_fixture(sam)
      {:ok, _} = Chat.join_room(scope(rae), room.id)
      parent = message_fixture(sam, room)
      {:ok, _} = reply(rae, room, parent)
      assert Chat.unread_thread_count(scope(sam)) == 1

      {:ok, _} = Chat.archive_room(scope(sam), room.id)
      assert Chat.unread_thread_count(scope(sam)) == 0
      assert {[%{unread?: false, parent: listed}], false} = Chat.list_followed_threads(scope(sam))
      assert listed.room.archived_at
    end

    test "a room archived a moment ago refuses a message or reply from a stale struct",
         %{sam: sam, general: general} do
      room = room_fixture(sam)
      parent = message_fixture(sam, room)
      stale = room
      {:ok, _} = Chat.archive_room(scope(sam), room.id)

      assert {:error, :archived} = Chat.create_message(scope(sam), stale, %{"body" => "late"})
      assert {:error, :archived} = reply(sam, stale, parent, "late reply")
      assert Repo.get!(Message, parent.id).reply_count == 0
      refute Repo.get_by(Message, body: "late")
      _ = general
    end

    test "a thread in a room the member can no longer read is not listed",
         %{sam: sam, rae: rae} do
      private = room_fixture(rae, kind: "private")
      {:ok, _} = Chat.add_member(scope(rae), private.id, sam.id)
      parent = message_fixture(sam, private)
      {:ok, _} = reply(rae, private, parent)
      assert Chat.unread_thread_count(scope(sam)) == 1

      {:ok, _} = Chat.leave_room(scope(sam), private.id)
      assert Chat.unread_thread_count(scope(sam)) == 0
      assert {[], false} = Chat.list_followed_threads(scope(sam))
    end
  end

  describe "query counts" do
    test "a page of a room with 50 threaded parents runs a bounded number of queries",
         %{sam: sam, rae: rae, owner: owner, general: general} do
      for n <- 1..50 do
        parent = message_fixture(sam, general, "Parent #{n}")
        replier = Enum.at([sam, rae, owner], rem(n, 3))
        {:ok, _} = reply(replier, general, parent)
      end

      count = count_queries(fn -> {:ok, _page, _} = Chat.list_messages(scope(sam), general) end)
      {:ok, page, _} = Chat.list_messages(scope(sam), general)
      assert length(page) == 50
      assert Enum.all?(page, &(&1.reply_count == 1 and &1.last_replier.name))
      # Access, the page, then one query each for authors, latest repliers,
      # files (M5), mentions and questions (M6), and for agents' owners when
      # an agent is among them: the same however many threads.
      assert count <= 9
    end
  end

  # Counts the Repo queries `fun` runs, through Ecto's telemetry event.
  defp count_queries(fun) do
    me = self()
    ref = make_ref()
    id = "count-queries-#{inspect(ref)}"

    :telemetry.attach(
      id,
      [:techat, :repo, :query],
      fn _, _, _, _ -> send(me, {ref, :query}) end,
      nil
    )

    fun.()
    :telemetry.detach(id)
    count_messages(ref, 0)
  end

  defp count_messages(ref, n) do
    receive do
      {^ref, :query} -> count_messages(ref, n + 1)
    after
      0 -> n
    end
  end
end
