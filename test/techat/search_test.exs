defmodule Techat.SearchTest do
  use Techat.DataCase

  alias Techat.{Chat, Search}
  alias Techat.Accounts.{Admin, Scope}

  setup do
    owner = owner_fixture(%{"name" => "Olive Owner"})
    sam = member_fixture(%{"name" => "Sam Taylor"})
    rae = member_fixture(%{"name" => "Rae Lee"})
    %{owner: owner, sam: sam, rae: rae, room: room_fixture(sam, %{name: "Plans"})}
  end

  defp scope(member), do: Scope.for_member(member)

  defp ids(scope, text, opts \\ []) do
    {:ok, %{results: results}} = Search.search(scope, text, opts)
    Enum.map(results, & &1.id)
  end

  defp private_room(creator, others \\ []) do
    room = room_fixture(creator, %{kind: "private"})
    for other <- others, do: {:ok, _} = Chat.add_member(scope(creator), room.id, other.id)
    room
  end

  test "prefixes intersect with visibility and existing filters", %{
    sam: sam,
    rae: rae,
    room: room
  } do
    visible = message_fixture(sam, room, "launch notes")
    secret = private_room(sam)
    message_fixture(sam, secret, "launch notes")
    other = member_fixture()
    {:ok, dm} = Chat.start_direct(scope(sam), [other.id])
    message_fixture(sam, dm, "launch notes")
    assert ids(scope(rae), ~s(from:"Sam Taylor")) == [visible.id]
    assert ids(scope(rae), ~s(from:"@sam taylor" in:plans "launch notes")) == [visible.id]
    assert ids(scope(rae), "in:plans", author: rae) == []
    assert ids(scope(rae), "in:plans in:general") == []

    for slug <- [secret.slug, dm.slug, "unknown"] do
      assert ids(scope(rae), "in:#{slug}") == []
      assert ids(scope(rae), "launch in:#{slug}") == []
    end

    for text <- ["from:", "in:", ~s(from:"Sam Taylor), ~s("in:plans"), "has:unknown"] do
      assert ids(scope(rae), text) == []
    end
  end

  test "in: matches quoted names, ignores case and leading #, and matches slug or name", %{
    sam: sam,
    rae: rae
  } do
    launch = room_fixture(sam, %{name: "Launch Plan"})
    msg = message_fixture(sam, launch, "roadmap notes")

    for q <- [
          ~s(in:"Launch Plan" roadmap),
          ~s(in:"launch plan" roadmap),
          ~s(in:"#Launch Plan" roadmap),
          ~s(in:#"Launch Plan" roadmap),
          "in:launch-plan roadmap",
          "in:Launch-Plan roadmap",
          "in:#launch-plan roadmap"
        ] do
      assert ids(scope(rae), q) == [msg.id], "failed for #{inspect(q)}"
    end

    # After a rename, both the old slug and the new name match.
    {:ok, _renamed} = Chat.rename_room(scope(sam), launch.id, %{"name" => "Lobby"})
    assert ids(scope(rae), "in:launch-plan roadmap") == [msg.id]
    assert ids(scope(rae), "in:Lobby roadmap") == [msg.id]
    assert ids(scope(rae), "in:#lobby roadmap") == [msg.id]

    # A private room the reader cannot see still matches nothing.
    secret = private_room(sam)
    message_fixture(sam, secret, "roadmap secret")
    assert ids(scope(rae), ~s(in:"#{secret.name}" roadmap)) == []
  end

  test "filter-only searches work via room and author options and return total count", %{
    sam: sam,
    rae: rae,
    room: room
  } do
    other = room_fixture(rae, %{name: "Other"})
    m1 = message_fixture(sam, room, "first")
    m2 = message_fixture(sam, room, "second")
    m3 = message_fixture(rae, other, "third")

    assert {:ok, %{results: results, total: 2}} = Search.search(scope(rae), "", room: room)
    assert Enum.map(results, & &1.id) == [m2.id, m1.id]

    assert {:ok, %{results: results, total: 1}} = Search.search(scope(rae), "", author: rae)
    assert Enum.map(results, & &1.id) == [m3.id]

    assert Search.search(scope(rae), "") == {:error, :blank}
  end

  describe "finding messages" do
    test "words match in any order, case and accent are ignored, newest first",
         %{sam: sam, rae: rae, room: room} do
      first = message_fixture(sam, room, "The Café menu is ready")
      second = message_fixture(sam, room, "menu for the cafe")
      _other = message_fixture(sam, room, "nothing to see")

      assert ids(scope(rae), "CAFÉ menu") == [second.id, first.id]
      assert ids(scope(rae), "menu cafe") == [second.id, first.id]
      assert ids(scope(rae), "menu zebra") == []
    end

    test "words in any script are found, whole or in a phrase", %{sam: sam, rae: rae, room: room} do
      for {body, queries} <- [
            {"Un café naïve über alles",
             ["café", "CAFE", "cafe\u0301", "naïve", "naive", "über", "uber", ~s("naïve über")]},
            {"Việt Nam ngày mưa", ["Việt", "viet", "mưa"]},
            {"мой чай и ёлка", ["мой", "МОЙ", "чай", "ёлка", "мои\u0306", ~s("мой чай")]},
            {"Μάλιστα, ο λόγος", ["μάλιστα", "ΜΆΛΙΣΤΑ", "λόγος", "ΛΌΓΟΣ"]},
            {"내일 회의 있어요", ["회의", "내일 회의", ~s("회의 있어요"), String.normalize("회의", :nfd)]},
            {"明日 会議 があります", ["会議", "があります", String.normalize("があります", :nfd)]},
            {"東京タワー", ["東京タワー"]},
            {"हिन्दी में लिखो", ["हिन्दी", "लिखो"]},
            {"שלום לכולם", ["שלום"]}
          ] do
        message = message_fixture(sam, room, body)

        for query <- queries do
          Search.SearchLimiter.reset()
          assert {query, ids(scope(rae), query)} == {query, [message.id]}
        end
      end
    end

    test "text saved in the decomposed form is found by the composed word", %{
      sam: sam,
      rae: rae,
      room: room
    } do
      message = message_fixture(sam, room, String.normalize("내일 회의, чай", :nfd))
      assert ids(scope(rae), "회의") == [message.id]
      assert ids(scope(rae), "чай") == [message.id]
    end

    test "letters that differ by more than a Latin accent are different letters", %{
      sam: sam,
      rae: rae,
      room: room
    } do
      message_fixture(sam, room, "мой か")
      assert ids(scope(rae), "мои") == []
      assert ids(scope(rae), "が") == []
    end

    test "marks with no letter are nothing to search for", %{rae: rae} do
      assert Search.search(scope(rae), "\u0301 \u0308") == {:error, :blank}
    end

    test "a quoted phrase matches only the words side by side", %{sam: sam, rae: rae, room: room} do
      together = message_fixture(sam, room, "the red door opens")
      _apart = message_fixture(sam, room, "the door is red")

      assert ids(scope(rae), ~s("red door")) == [together.id]
    end

    test "results come with author and room, and the words to mark", %{
      sam: sam,
      rae: rae,
      room: room
    } do
      message_fixture(sam, room, "Hello there")
      {:ok, %{results: [result], words: words}} = Search.search(scope(rae), "HELLO")

      assert result.author.name == "Sam Taylor"
      assert result.room.id == room.id
      assert words == ["hello"]
    end

    test "pages hold #{Search.page_size()} newest first", %{sam: sam, rae: rae, room: room} do
      for n <- 1..45, do: message_fixture(sam, room, "common word #{n}")

      {:ok, first} = Search.search(scope(rae), "common")
      {:ok, second} = Search.search(scope(rae), "common", page: 2)
      {:ok, third} = Search.search(scope(rae), "common", page: 3)

      assert {length(first.results), first.more?} == {20, true}
      assert {length(second.results), second.more?} == {20, true}
      assert {length(third.results), third.more?} == {5, false}

      all = Enum.flat_map([first, second, third], & &1.results)
      assert Enum.map(all, & &1.id) == all |> Enum.map(& &1.id) |> Enum.sort(:desc)
      assert length(Enum.uniq_by(all, & &1.id)) == 45
    end

    test "filters by room and by author", %{sam: sam, rae: rae, room: room} do
      other = room_fixture(rae, %{name: "Other"})
      {:ok, _} = Chat.join_room(scope(rae), room.id)
      in_plans = message_fixture(sam, room, "budget in plans")
      by_rae = message_fixture(rae, room, "budget from rae")
      in_other = message_fixture(rae, other, "budget in other")

      assert ids(scope(sam), "budget") == [in_other.id, by_rae.id, in_plans.id]
      assert ids(scope(sam), "budget", room: room) == [by_rae.id, in_plans.id]
      assert ids(scope(sam), "budget", room: other.id) == [in_other.id]
      assert ids(scope(sam), "budget", author: rae) == [in_other.id, by_rae.id]
      assert ids(scope(sam), "budget", room: room, author: rae.id) == [by_rae.id]
      assert ids(scope(sam), "budget", author: to_string(sam.id)) == [in_plans.id]
    end

    test "a filter that is not an id finds nothing", %{sam: sam, room: room} do
      message_fixture(sam, room, "budget")

      for bad <- ["abc", "0", "-1", "1.5", "99999999999999999999", %{}, [1]] do
        assert ids(scope(sam), "budget", room: bad) == []
        assert ids(scope(sam), "budget", author: bad) == []
      end
    end

    test "a page that is not a number is the first page", %{sam: sam, room: room} do
      message_fixture(sam, room, "budget")

      for page <- [nil, 0, -3, "2", :x] do
        assert {:ok, %{page: 1, results: [_]}} = Search.search(scope(sam), "budget", page: page)
      end
    end

    test "a missing scope is refused" do
      assert Search.search(nil, "anything") == {:error, :not_found}
    end
  end

  describe "who can find what" do
    test "a private room's messages are found only by its members", %{
      sam: sam,
      rae: rae,
      owner: owner
    } do
      room = private_room(sam)
      message = message_fixture(sam, room, "the secret plan")

      assert ids(scope(sam), "secret") == [message.id]
      assert ids(scope(rae), "secret") == []
      assert ids(scope(owner), "secret") == []
    end

    test "an open room is found by members who have not joined it", %{sam: sam, rae: rae} do
      room = room_fixture(sam, %{name: "Open"})
      message = message_fixture(sam, room, "welcome everyone")

      refute Chat.member?(scope(rae), room)
      assert ids(scope(rae), "welcome") == [message.id]
    end

    test "after leaving a private room its old messages are no longer found", %{
      sam: sam,
      rae: rae
    } do
      room = private_room(sam, [rae])
      message = message_fixture(sam, room, "private budget")
      assert ids(scope(rae), "budget") == [message.id]

      {:ok, _} = Chat.leave_room(scope(rae), room.id)

      assert ids(scope(rae), "budget") == []
      assert ids(scope(sam), "budget") == [message.id]
    end

    test "removing the membership after indexing hides the room's messages", %{
      sam: sam,
      rae: rae
    } do
      room = private_room(sam, [rae])
      message_fixture(sam, room, "private budget")

      Repo.delete_all(
        from(m in Techat.Chat.Membership, where: m.room_id == ^room.id and m.member_id == ^rae.id)
      )

      assert ids(scope(rae), "budget") == []
    end

    test "an archived room is found only by those who may still read it", %{
      sam: sam,
      rae: rae
    } do
      private = private_room(sam)
      message = message_fixture(sam, private, "archived budget")
      {:ok, _} = Chat.archive_room(scope(sam), private.id)

      open = room_fixture(sam, %{name: "Old open"})
      open_message = message_fixture(sam, open, "archived budget too")
      {:ok, _} = Chat.archive_room(scope(sam), open.id)

      # An archived room is read-only, not hidden: the access rule is the same.
      assert ids(scope(sam), "budget") == [open_message.id, message.id]
      assert ids(scope(rae), "budget") == [open_message.id]
    end

    test "a deactivated member finds nothing", %{sam: sam, rae: rae, owner: owner, room: room} do
      message_fixture(sam, room, "budget")
      assert [_] = ids(scope(rae), "budget")

      {:ok, _} = Admin.deactivate_member(scope(owner), rae.id)

      assert ids(scope(rae), "budget") == []
      assert Search.list_authors(scope(rae)) == []
    end
  end

  describe "keeping the index in step" do
    test "an edited message is found by its new text only", %{sam: sam, rae: rae, room: room} do
      message = message_fixture(sam, room, "the old wording")
      {:ok, _} = Chat.update_message(scope(sam), message.id, %{"body" => "the fresh phrasing"})

      assert ids(scope(rae), "old") == []
      assert ids(scope(rae), "wording") == []
      assert ids(scope(rae), "fresh phrasing") == [message.id]
    end

    test "a removed message is not found and leaves the index", %{
      sam: sam,
      rae: rae,
      room: room
    } do
      message = message_fixture(sam, room, "temporary words")
      assert ids(scope(rae), "temporary") == [message.id]

      {:ok, _} = Chat.delete_message(scope(sam), message.id)

      assert ids(scope(rae), "temporary") == []

      assert %{rows: [[0]]} =
               Repo.query!("SELECT count(*) FROM messages_fts WHERE rowid = ?", [message.id])
    end

    test "a message that fails to save is not indexed", %{sam: sam, rae: rae, room: room} do
      assert {:error, %Ecto.Changeset{}} =
               Chat.create_message(scope(sam), room, %{"body" => "  "})

      assert %{rows: [[0]]} = Repo.query!("SELECT count(*) FROM messages_fts")
      assert ids(scope(rae), "anything") == []
    end

    test "the index holds the plain text, not the Markdown", %{sam: sam, rae: rae, room: room} do
      link = message_fixture(sam, room, "see [the roadmap](https://hidden-host.example.org/docs)")
      code = message_fixture(sam, room, "run this:\n\n```elixir\nIO.puts(:gizmo)\n```")
      bold = message_fixture(sam, room, "this is **very** `inline` _important_")
      typed = message_fixture(sam, room, "visit https://typed-host.example.org/page today")

      assert ids(scope(rae), "roadmap") == [link.id]
      assert ids(scope(rae), "hidden") == []
      assert ids(scope(rae), "docs") == []
      assert ids(scope(rae), "https") == [typed.id]

      assert ids(scope(rae), "gizmo") == [code.id]
      assert ids(scope(rae), "elixir") == []

      assert ids(scope(rae), "very inline important") == [bold.id]
      assert ids(scope(rae), "typed-host") == [typed.id]
    end

    test "text that looks like HTML is searchable as the text it is", %{
      sam: sam,
      rae: rae,
      room: room
    } do
      message = message_fixture(sam, room, "<script>alert(1)</script>")
      assert ids(scope(rae), "alert") == [message.id]
    end
  end

  describe "replies in threads" do
    setup %{rae: rae, room: room} do
      {:ok, _} = Chat.join_room(scope(rae), room.id)
      :ok
    end

    defp reply(member, room, parent, body, extra \\ %{}) do
      attrs = Map.merge(%{"body" => body, "parent_id" => parent.id}, extra)
      {:ok, reply} = Chat.create_message(scope(member), room, attrs)
      reply
    end

    test "a reply is indexed and found, with its parent id", %{sam: sam, rae: rae, room: room} do
      parent = message_fixture(sam, room, "launch plan")
      reply = reply(rae, room, parent, "the **zebra** schedule slips")

      {:ok, %{results: [found]}} = Search.search(scope(sam), "zebra")
      assert found.id == reply.id
      assert found.parent_id == parent.id
      assert ids(scope(sam), "launch zebra") == []
    end

    test "a reply sent only to the thread and one also sent to the room are both found", %{
      sam: sam,
      rae: rae,
      room: room
    } do
      parent = message_fixture(sam, room, "launch plan")
      thread_only = reply(rae, room, parent, "quokka in the thread")
      also = reply(rae, room, parent, "quokka in both", %{"also_in_room" => "true"})

      assert ids(scope(sam), "quokka") == [also.id, thread_only.id]
    end

    test "an edited reply is found by its new text only, a removed one not at all", %{
      sam: sam,
      rae: rae,
      room: room
    } do
      parent = message_fixture(sam, room, "launch plan")
      reply = reply(rae, room, parent, "first wording")

      {:ok, _} = Chat.update_message(scope(rae), reply.id, %{"body" => "second wording"})
      assert ids(scope(sam), "first") == []
      assert ids(scope(sam), "second") == [reply.id]

      {:ok, _} = Chat.delete_message(scope(rae), reply.id)
      assert ids(scope(sam), "second") == []

      assert %{rows: [[0]]} =
               Repo.query!("SELECT count(*) FROM messages_fts WHERE rowid = ?", [reply.id])
    end

    test "a reply in a private room is found only by its members", %{sam: sam, rae: rae} do
      room = private_room(sam)
      parent = message_fixture(sam, room, "secret launch")
      reply = reply(sam, room, parent, "secret quokka")

      assert ids(scope(sam), "quokka") == [reply.id]
      assert ids(scope(rae), "quokka") == []
    end
  end

  describe "files" do
    import Techat.UploadsFixtures, only: [png: 0, temp_file: 2, stored_files: 0]

    test "a message of only files is indexed as empty and found by no words, its file name included",
         %{sam: sam, rae: rae, room: room} do
      {:ok, message} =
        Chat.create_message(scope(sam), room, %{"body" => ""}, [temp_file(png(), "roadmap.png")])

      assert ids(scope(rae), "has:file") == [message.id]
      assert ids(scope(rae), "in:plans has:file") == [message.id]
      assert [_] = stored_files()

      assert %{rows: [[""]]} =
               Repo.query!("SELECT body FROM messages_fts WHERE rowid = ?", [message.id])

      assert ids(scope(rae), "roadmap") == []
      assert ids(scope(rae), "png") == []

      # Removing it takes it out of the index like any message.
      {:ok, _} = Chat.delete_message(scope(sam), message.id)

      assert %{rows: [[0]]} =
               Repo.query!("SELECT count(*) FROM messages_fts WHERE rowid = ?", [message.id])
    end

    test "a message with text and a file is found by its text only", %{
      sam: sam,
      rae: rae,
      room: room
    } do
      {:ok, message} =
        Chat.create_message(scope(sam), room, %{"body" => "the quokka photo"}, [
          temp_file(png(), "roadmap.png")
        ])

      assert ids(scope(rae), ~s(quokka from:"Sam Taylor" in:plans has:file)) == [message.id]
      assert ids(scope(rae), "quokka") == [message.id]
      assert ids(scope(rae), "roadmap") == []

      # Editing the text keeps the file and re-indexes the text.
      {:ok, _} = Chat.update_message(scope(sam), message.id, %{"body" => "the zebra photo"})
      assert ids(scope(rae), "zebra") == [message.id]
      assert ids(scope(rae), "quokka") == []
    end

    test "editing a files-only message to nothing keeps it indexed as empty", %{
      sam: sam,
      room: room
    } do
      {:ok, message} =
        Chat.create_message(scope(sam), room, %{"body" => ""}, [temp_file(png(), "a.png")])

      assert {:ok, _} = Chat.update_message(scope(sam), message.id, %{"body" => ""})

      assert %{rows: [[""]]} =
               Repo.query!("SELECT body FROM messages_fts WHERE rowid = ?", [message.id])
    end
  end

  describe "mentions" do
    setup %{rae: rae, room: room} do
      {:ok, _} = Chat.join_room(scope(rae), room.id)
      :ok
    end

    test "the index holds the @name that was typed, never the marks, and the name finds the message",
         %{sam: sam, rae: rae, room: room} do
      message = message_fixture(sam, room, "thanks @Rae Lee for the budget")

      assert Repo.all(from(m in Techat.Chat.Mention, where: m.message_id == ^message.id)) != []
      assert ids(scope(sam), "rae lee") == [message.id]
      assert ids(scope(sam), "@Rae") == [message.id]
      assert ids(scope(rae), "budget") == [message.id]

      %{rows: [[text]]} =
        Repo.query!("SELECT body FROM messages_fts WHERE rowid = ?", [message.id])

      assert text == "thanks @Rae Lee for the budget"
      refute text =~ ~r/[\x{E000}\x{E001}]/u
    end

    test "private-use characters typed into a message are not indexed", %{
      sam: sam,
      rae: rae,
      room: room
    } do
      message = message_fixture(sam, room, "fake \u{E000}7\u{E001} mark")

      %{rows: [[text]]} =
        Repo.query!("SELECT body FROM messages_fts WHERE rowid = ?", [message.id])

      assert text == "fake 7 mark"
      assert ids(scope(rae), "mark") == [message.id]
    end

    test "an edit that adds or drops a mention is found by the new text", %{
      sam: sam,
      room: room
    } do
      message = message_fixture(sam, room, "hello @Rae Lee")
      {:ok, _} = Chat.update_message(scope(sam), message.id, %{"body" => "hello there"})

      assert ids(scope(sam), "rae") == []
      assert ids(scope(sam), "hello there") == [message.id]
    end
  end

  describe "direct messages" do
    test "are found by their members and by nobody else", %{sam: sam, rae: rae, owner: owner} do
      {:ok, dm} = Chat.start_direct(scope(sam), [rae.id])
      message = message_fixture(sam, dm, "private quokka plans")

      assert ids(scope(sam), "quokka") == [message.id]
      assert ids(scope(rae), "quokka") == [message.id]
      assert ids(scope(owner), "quokka") == []
      assert ids(scope(owner), "quokka", room: dm) == []
      assert ids(scope(owner), "quokka", room: dm.id) == []
    end
  end

  describe "former members" do
    test "a deactivated member's old messages can be filtered by author and are listed once",
         %{sam: sam, rae: rae, owner: owner, room: room} do
      {:ok, _} = Chat.join_room(scope(rae), room.id)
      old = message_fixture(rae, room, "budget from rae")
      message_fixture(sam, room, "budget from sam")
      {:ok, _} = Admin.deactivate_member(scope(owner), rae.id)

      assert ids(scope(sam), "budget", author: rae) == [old.id]
      assert Enum.map(Search.list_authors(scope(sam)), & &1.name) == ["Olive Owner", "Sam Taylor"]
      assert Enum.map(Search.list_former_authors(scope(sam)), & &1.name) == ["Rae Lee"]
    end

    test "a deactivated member the searcher has never seen a message from is not listed", %{
      sam: sam,
      rae: rae,
      owner: owner
    } do
      private = private_room(rae)
      message_fixture(rae, private, "hidden")
      {:ok, _} = Admin.deactivate_member(scope(owner), rae.id)

      assert Search.list_former_authors(scope(sam)) == []
    end
  end

  describe "a room filter reveals nothing" do
    test "a private room's slug or id answers as a room that does not exist", %{
      sam: sam,
      rae: rae,
      room: room
    } do
      secret = private_room(sam)
      message_fixture(sam, secret, "budget in secret")
      open = message_fixture(sam, room, "budget in plans")

      nothing = {:ok, %{results: [], page: 1, more?: false, words: ["budget"], total: 0}}

      for filter <- [secret, secret.id, to_string(secret.id), "no-such-room", 999_999] do
        assert Search.search(scope(rae), "budget", room: filter) == nothing
      end

      # The same filter, for someone who may read the room, finds it.
      assert [_] = ids(scope(sam), "budget", room: secret)
      assert ids(scope(rae), "budget") == [open.id]
    end
  end

  describe "what a member types is only words" do
    setup %{sam: sam, room: room} do
      messages = %{
        both: message_fixture(sam, room, "alpha beta"),
        alpha: message_fixture(sam, room, "alpha"),
        beta: message_fixture(sam, room, "beta only"),
        alphabet: message_fixture(sam, room, "alphabet soup"),
        gamma: message_fixture(sam, room, "gamma")
      }

      %{m: messages}
    end

    test "OR, NEAR, a column filter, a minus and a star are plain words", %{
      sam: sam,
      m: m
    } do
      me = scope(sam)

      assert ids(me, "alpha OR gamma") == []
      assert ids(me, "alpha or beta") == []
      assert ids(me, "NEAR(alpha beta)") == []
      assert ids(me, "body:beta") == []
      assert ids(me, "-beta alpha") == [m.both.id]
      assert ids(me, "alpha*") == [m.alpha.id, m.both.id] |> Enum.sort(:desc)
      assert ids(me, "alpha AND NOT beta") == []
      assert ids(me, "alpha beta") == [m.both.id]
    end

    test "quotes, stars, colons and brackets alone raise nothing and find nothing", %{sam: sam} do
      for text <- [
            ~s("),
            ~s(""),
            ~s("""),
            "*",
            "**",
            "-",
            "(",
            ")",
            "()",
            ":",
            "a:",
            "^",
            "{}",
            "\\"
          ] do
        assert Search.search(scope(sam), text) in [
                 {:error, :blank},
                 {:ok, %{results: [], page: 1, more?: false, words: [], total: 0}}
               ] or
                 match?({:ok, %{results: []}}, Search.search(scope(sam), text)),
               "unexpected answer for #{inspect(text)}"
      end
    end

    test "syntax mixed with words never raises", %{sam: sam, m: m} do
      me = scope(sam)

      for text <- [
            ~s(alpha "),
            ~s("alpha),
            ~s(alpha" beta),
            "alpha (",
            "(alpha",
            "alpha)",
            "col:x",
            "alpha NEAR/3 beta",
            ~s(alpha "beta" "),
            "alpha \u0000 beta",
            "alpha ^beta",
            "{alpha}"
          ] do
        assert {:ok, %{results: results}} = Search.search(me, text), inspect(text)
        assert Enum.all?(results, &(&1.id in [m.both.id, m.alpha.id, m.beta.id, m.alphabet.id]))
      end
    end

    test "a blank or symbol-only query says what to type", %{sam: sam} do
      for text <- ["", "   ", "\n\t", ~s("), "*", "-", "!!!", "...", "😀"] do
        assert Search.search(scope(sam), text) == {:error, :blank}, inspect(text)
      end

      assert Search.search(scope(sam), nil) == {:error, :blank}
      assert Search.search(scope(sam), %{"a" => "b"}) == {:error, :blank}
      assert Search.search(scope(sam), <<255, 254>>) == {:error, :blank}
    end

    test "a very long query is refused, not searched", %{sam: sam} do
      assert Search.search(scope(sam), String.duplicate("alpha ", 900)) == {:error, :too_long}
      assert Search.search(scope(sam), String.duplicate("a", 5_000)) == {:error, :too_long}

      assert Search.search(scope(sam), Enum.map_join(1..13, " ", &"w#{&1}")) ==
               {:error, :too_long}

      assert {:ok, _} = Search.search(scope(sam), Enum.map_join(1..12, " ", &"w#{&1}"))
    end
  end

  describe "the limit" do
    test "a member searching in a loop is told to wait", %{sam: sam} do
      Application.put_env(:techat, Search.SearchLimiter, per_member: 3)
      Search.SearchLimiter.reset()

      on_exit(fn ->
        Application.put_env(:techat, Search.SearchLimiter, per_member: 1_000_000)
        Search.SearchLimiter.reset()
      end)

      results = for _ <- 1..5, do: Search.search(scope(sam), "budget")

      assert [{:ok, _}, {:ok, _}, {:ok, _}, {:error, :too_fast}, {:error, :too_fast}] = results
      # Someone else is not slowed down by it, and a blank search costs nothing.
      assert {:ok, _} = Search.search(scope(member_fixture()), "budget")
      assert Search.search(scope(sam), "") == {:error, :blank}
    end
  end

  describe "the member list for the from filter" do
    test "lists active members by name", %{sam: sam, rae: rae, owner: owner} do
      assert Enum.map(Search.list_authors(scope(sam)), & &1.name) == [
               "Olive Owner",
               "Rae Lee",
               "Sam Taylor"
             ]

      {:ok, _} = Admin.deactivate_member(scope(owner), rae.id)
      assert Enum.map(Search.list_authors(scope(sam)), & &1.name) == ["Olive Owner", "Sam Taylor"]
    end
  end
end
