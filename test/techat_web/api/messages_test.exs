defmodule TechatWeb.Api.MessagesTest do
  use TechatWeb.ApiCase

  alias Techat.Chat
  alias Techat.Accounts.Agents

  defp post_message(token, slug, body), do: post_json(token, "/api/rooms/#{slug}/messages", body)

  describe "posting and reading" do
    test "posts, then reads the message back as Markdown text with its author",
         %{token: token, sam: sam} do
      conn =
        post_message(token, "general", %{"body" => "**Done**, @Sam", "work_label" => "techat"})

      posted = json!(conn, 201)

      assert %{
               "id" => id,
               "room" => "general",
               "author" => %{"name" => "Claude", "kind" => "agent", "owner" => "Sam"},
               "body" => "**Done**, @Sam",
               "mentions" => [mentioned],
               "thread" => nil,
               "work_label" => "techat",
               "deleted" => false,
               "edited_at" => nil,
               "files" => [],
               "question" => nil
             } = posted

      assert mentioned == sam.id
      assert posted["created_at"] =~ ~r/\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ\z/
      refute Map.has_key?(posted, "body_html")

      assert %{"messages" => [%{"id" => ^id}], "more" => false} =
               json!(get_api(token, "/api/rooms/general/messages"), 200)
    end

    test "a person's message carries kind person and no owner", %{
      token: token,
      sam: sam,
      general: g
    } do
      message_fixture(sam, g, "From a person")

      assert %{"messages" => [%{"author" => author}]} =
               json!(get_api(token, "/api/rooms/general/messages"), 200)

      assert author == %{"id" => sam.id, "name" => "Sam", "kind" => "person"}
    end

    test "pages newest first with before, after and limit", %{token: token, sam: sam, general: g} do
      ids = for n <- 1..5, do: message_fixture(sam, g, "M#{n}").id
      [m1, m2, m3, m4, m5] = ids

      page = json!(get_api(token, "/api/rooms/general/messages?limit=2"), 200)
      assert Enum.map(page["messages"], & &1["id"]) == [m5, m4]
      assert page["more"]

      page = json!(get_api(token, "/api/rooms/general/messages?limit=2&before=#{m4}"), 200)
      assert Enum.map(page["messages"], & &1["id"]) == [m3, m2]
      assert page["more"]

      page = json!(get_api(token, "/api/rooms/general/messages?limit=10&before=#{m2}"), 200)
      assert Enum.map(page["messages"], & &1["id"]) == [m1]
      refute page["more"]

      page = json!(get_api(token, "/api/rooms/general/messages?after=#{m1}&limit=2"), 200)
      assert Enum.map(page["messages"], & &1["id"]) == [m3, m2]
      assert page["more"]

      page = json!(get_api(token, "/api/rooms/general/messages?after=#{m5}"), 200)
      assert page["messages"] == []
      refute page["more"]
    end

    test "a limit above 100, below 1 or not a number is 400", %{token: token} do
      for q <- [
            "limit=101",
            "limit=0",
            "limit=-1",
            "limit=x",
            "limit=1.5",
            "before=x",
            "after=-3"
          ] do
        assert error!(get_api(token, "/api/rooms/general/messages?" <> q), 400) == "bad_request"
      end

      assert error!(get_api(token, "/api/rooms/general/messages?before=5&after=1"), 400) ==
               "bad_request"
    end

    test "replies in a thread, follows it, and reads it back", %{
      token: token,
      sam: sam,
      general: g,
      agent: agent
    } do
      parent = message_fixture(sam, g, "Parent")

      reply =
        json!(post_message(token, "general", %{"body" => "Reply", "thread" => parent.id}), 201)

      assert reply["thread"] == parent.id
      assert Chat.following?(Scope.for_member(agent), parent)
      assert Chat.unread_thread_count(Scope.for_member(agent)) == 0

      thread = json!(get_api(token, "/api/messages/#{parent.id}/thread"), 200)
      assert thread["parent"]["id"] == parent.id
      assert thread["parent"]["reply_count"] == 1
      assert [%{"id" => id, "body" => "Reply"}] = thread["replies"]
      assert id == reply["id"]
      refute thread["more"]

      # A reply's id opens its parent's thread.
      assert %{"parent" => %{"id" => pid}} =
               json!(get_api(token, "/api/messages/#{reply["id"]}/thread"), 200)

      assert pid == parent.id
    end

    test "lists a message's files but serves none", %{token: token, sam: sam, general: g} do
      file = temp_file(png(), "shot.png")
      {:ok, _} = Chat.create_message(Scope.for_member(sam), g, %{"body" => "See"}, [file])

      assert %{"messages" => [%{"files" => [f]}]} =
               json!(get_api(token, "/api/rooms/general/messages"), 200)

      assert %{"name" => "shot.png", "type" => "image/png", "size" => size} = f
      assert size > 0
    end
  end

  describe "rooms the agent was not added to" do
    setup %{owner: owner, sam: sam} do
      open = room_fixture(sam, %{name: "Open elsewhere", kind: "open"})
      private = room_fixture(sam, %{name: "Private elsewhere", kind: "private"})
      {:ok, direct} = Chat.start_direct(Scope.for_member(sam), [owner.id])
      rooms = [open, private, direct]
      messages = for room <- rooms, do: message_fixture(sam, room, "Secret")
      %{rooms: rooms, messages: messages}
    end

    test "are 404 for every read and write, open rooms included",
         %{token: token, rooms: rooms, messages: messages} do
      for {room, message} <- Enum.zip(rooms, messages) do
        assert error!(get_api(token, "/api/rooms/#{room.slug}/messages"), 404) == "not_found"

        assert error!(post_message(token, room.slug, %{"body" => "Hi"}), 404) == "not_found"

        assert error!(
                 post_json(token, "/api/rooms/#{room.slug}/questions", %{"body" => "?"}),
                 404
               ) == "not_found"

        assert error!(get_api(token, "/api/messages/#{message.id}/thread"), 404) == "not_found"

        # A thread parent from such a room, posted to a room it is in.
        assert error!(
                 post_message(token, "general", %{"body" => "Hi", "thread" => message.id}),
                 404
               ) == "not_found"
      end

      %{"rooms" => listed} = json!(get_api(token, "/api/rooms"), 200)
      assert Enum.map(listed, & &1["slug"]) == ["general"]
    end

    test "a room that does not exist is the same 404", %{token: token} do
      assert error!(get_api(token, "/api/rooms/no-such-room/messages"), 404) == "not_found"
      assert error!(get_api(token, "/api/messages/999999/thread"), 404) == "not_found"
    end

    test "removing the agent from a room shuts it out at once",
         %{token: token, sam: sam, agent: agent, general: g} do
      {:ok, _} = Agents.remove_from_room(Scope.for_member(sam), agent.id, g.id)
      assert error!(get_api(token, "/api/rooms/general/messages"), 404) == "not_found"
    end
  end

  describe "refused values" do
    test "a blank or too long body, or a bad work label, is 422 with the reason", %{token: token} do
      assert error!(post_message(token, "general", %{"body" => "  "}), 422) == "invalid_body"

      long = String.duplicate("x", 10_001)
      assert error!(post_message(token, "general", %{"body" => long}), 422) == "invalid_body"

      conn =
        post_message(token, "general", %{"body" => "x", "work_label" => String.duplicate("l", 41)})

      assert error!(conn, 422) == "invalid_work_label"
    end

    test "an archived room refuses posts", %{token: token, sam: sam} do
      room = room_fixture(sam, %{name: "Soon archived"})

      {:ok, _} =
        Agents.add_to_room(
          Scope.for_member(sam),
          Enum.at(Agents.list_agents(Scope.for_member(sam)), 0).id,
          room.id
        )

      {:ok, _} = Chat.archive_room(Scope.for_member(sam), room.id)
      assert error!(post_message(token, room.slug, %{"body" => "x"}), 422) == "archived"
    end
  end

  describe "Idempotency-Key" do
    test "the same key twice makes one message", %{token: token, general: g, sam: sam} do
      headers = [{"idempotency-key", "post-1"}]

      first =
        json!(post_json(token, "/api/rooms/general/messages", %{"body" => "Once"}, headers), 201)

      again =
        json!(post_json(token, "/api/rooms/general/messages", %{"body" => "Once"}, headers), 201)

      assert first["id"] == again["id"]
      {:ok, messages, _} = Chat.list_messages(Scope.for_member(sam), g)
      assert Enum.count(messages, &(&1.body == "Once")) == 1
    end

    test "the same key twice at once makes one message", %{token: token, general: g, sam: sam} do
      headers = [{"idempotency-key", "race-1"}]

      ids =
        1..2
        |> Enum.map(fn _ ->
          Task.async(fn ->
            post_json(token, "/api/rooms/general/messages", %{"body" => "Raced"}, headers)
          end)
        end)
        |> Enum.map(&Task.await(&1, 10_000))
        |> Enum.map(&json!(&1, 201)["id"])

      assert [id, id] = ids
      {:ok, messages, _} = Chat.list_messages(Scope.for_member(sam), g)
      assert Enum.count(messages, &(&1.body == "Raced")) == 1
    end

    test "a refused post frees the key; a bad key is 400", %{token: token} do
      headers = [{"idempotency-key", "retry-me"}]
      conn = post_json(token, "/api/rooms/general/messages", %{"body" => " "}, headers)
      assert error!(conn, 422)
      conn = post_json(token, "/api/rooms/general/messages", %{"body" => "Now"}, headers)
      assert json!(conn, 201)["body"] == "Now"

      for bad <- ["has space", String.duplicate("k", 201), "é"] do
        conn =
          post_json(token, "/api/rooms/general/messages", %{"body" => "x"}, [
            {"idempotency-key", bad}
          ])

        assert error!(conn, 400) == "bad_request"
      end
    end

    test "keys belong to one agent", %{token: token, sam: sam, general: g} do
      {_other, other_token} = agent_fixture(sam, rooms: [g])
      headers = [{"idempotency-key", "shared"}]
      a = json!(post_json(token, "/api/rooms/general/messages", %{"body" => "A"}, headers), 201)

      b =
        json!(
          post_json(other_token, "/api/rooms/general/messages", %{"body" => "B"}, headers),
          201
        )

      assert a["id"] != b["id"]
    end
  end

  describe "rate limits" do
    test "an agent may post 60 times a minute by default" do
      # Counted straight, in well under a second; counted again in the rare
      # case a clock minute ended in between.
      count = fn ->
        Techat.Accounts.AgentLimiter.reset()
        minute = div(System.system_time(:second), 60)
        results = for _ <- 1..61, do: Techat.Accounts.AgentLimiter.hit(:post, 999_999)
        {results, minute == div(System.system_time(:second), 60)}
      end

      {results, same_minute?} = count.()
      results = if same_minute?, do: results, else: elem(count.(), 0)

      assert Enum.take(results, 60) == List.duplicate(:ok, 60)
      assert {:error, seconds} = List.last(results)
      assert seconds in 1..60
    end

    test "a post past the limit in a minute is 429 with Retry-After", %{token: token} do
      # A small limit, so the posts fit well inside one clock minute even on a
      # loaded machine; 60 posts there could cross into the next (#126).
      old = Application.get_env(:techat, Techat.Accounts.AgentLimiter, [])
      Application.put_env(:techat, Techat.Accounts.AgentLimiter, posts_per_minute: 5)
      on_exit(fn -> Application.put_env(:techat, Techat.Accounts.AgentLimiter, old) end)

      for n <- 1..5 do
        assert json!(post_message(token, "general", %{"body" => "Post #{n}"}), 201)
      end

      conn = post_message(token, "general", %{"body" => "One too many"})
      assert error!(conn, 429) == "rate_limited"
      assert [seconds] = get_resp_header(conn, "retry-after")
      assert String.to_integer(seconds) in 1..60
    end

    test "reads have their own limit, set by configuration", %{token: token} do
      old = Application.get_env(:techat, Techat.Accounts.AgentLimiter, [])
      Application.put_env(:techat, Techat.Accounts.AgentLimiter, reads_per_minute: 3)
      on_exit(fn -> Application.put_env(:techat, Techat.Accounts.AgentLimiter, old) end)

      for _ <- 1..3, do: assert(json!(get_api(token, "/api/rooms"), 200))
      assert error!(get_api(token, "/api/rooms"), 429) == "rate_limited"
      # Posting still works: posts count apart.
      assert json!(post_message(token, "general", %{"body" => "Still posting"}), 201)
    end

    test "each token counts apart", %{token: token, sam: sam, general: g} do
      old = Application.get_env(:techat, Techat.Accounts.AgentLimiter, [])
      Application.put_env(:techat, Techat.Accounts.AgentLimiter, reads_per_minute: 1)
      on_exit(fn -> Application.put_env(:techat, Techat.Accounts.AgentLimiter, old) end)

      {_other, other_token} = agent_fixture(sam, rooms: [g])
      assert json!(get_api(token, "/api/rooms"), 200)
      assert error!(get_api(token, "/api/rooms"), 429)
      assert json!(get_api(other_token, "/api/rooms"), 200)
    end
  end

  describe "search" do
    test "finds messages in the agent's rooms only, with the message shape",
         %{token: token, sam: sam, general: g} do
      other = room_fixture(sam, %{name: "Not for agents", kind: "open"})
      message_fixture(sam, other, "quokka elsewhere")
      m = message_fixture(sam, g, "quokka here")

      # A room the agent may not read is named as one that does not exist.
      for q <- ["in:#{other.slug}", ~s(private in:"Nope Room")] do
        conn = get_api(token, "/api/search?" <> URI.encode_query(%{"q" => q}))

        assert %{"error" => %{"code" => "no_such_room", "message" => message}} =
                 json!(conn, 422)

        assert message in [~s(No room named "#{other.slug}".), ~s(No room named "Nope Room".)]
      end

      assert %{"results" => [_]} = json!(get_api(token, "/api/search?q=in:general%20quokka"), 200)
      body = json!(get_api(token, "/api/search?q=quokka"), 200)
      assert [%{"id" => id, "room" => "general", "url" => url}] = body["results"]
      assert id == m.id
      assert url =~ "/rooms/general?at=#{m.id}"
      assert body["page"] == 1
      refute body["more"]

      assert %{"results" => [_]} = json!(get_api(token, "/api/search?q=quokka&room=general"), 200)

      assert error!(get_api(token, "/api/search?q=quokka&room=#{other.slug}"), 404) ==
               "not_found"
    end

    test "refuses a missing, blank or malformed query", %{token: token} do
      assert error!(get_api(token, "/api/search"), 400) == "bad_request"
      assert error!(get_api(token, "/api/search?q[]=x"), 400) == "bad_request"
      assert error!(get_api(token, "/api/search?q=%21%21"), 422) == "blank"
      assert error!(get_api(token, "/api/search?q=x&page=0"), 400) == "bad_request"

      assert error!(get_api(token, "/api/search?q=" <> String.duplicate("a", 201)), 422) ==
               "too_long"

      # A null byte is only a character to search for: never a 500.
      assert %{"results" => []} = json!(get_api(token, "/api/search?q=a%00b"), 200)
    end
  end
end
