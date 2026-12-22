defmodule TechatWeb.DesktopNotificationsControllerTest do
  # `GET /desktop/notifications`: the desktop app's page asks what to show
  # as notifications. Each event runs through Web Push too, to a fake push
  # service, and the feed must give exactly what the push decision gave:
  # an item with the push's own title, body and address when Lee was
  # pushed, nothing when Lee was not.
  use TechatWeb.ConnCase

  import Ecto.Query, only: [from: 2]

  alias Techat.{Chat, FakePush, Questions, Repo}
  alias Techat.Accounts.Scope
  alias Techat.Chat.ActionLimiter
  alias Techat.Push.{Holds, Throttle}

  defp scope(member), do: Scope.for_member(member)

  # Web Push runs only in the tests tagged `:push`, which wait for every
  # delivery to end; elsewhere a delivery could outlive its test.
  setup %{conn: conn} = context do
    previous = Application.get_env(:techat, Techat.Push)

    Application.put_env(:techat, Techat.Push,
      enabled: Map.get(context, :push, false),
      allow_loopback: true,
      report_to: self()
    )

    on_exit(fn -> Application.put_env(:techat, Techat.Push, previous) end)
    Throttle.reset()
    Holds.reset()
    ActionLimiter.reset()

    owner = owner_fixture(%{name: "Olive"})
    sam = member_fixture(%{name: "Sam"})
    lee = member_fixture(%{name: "Lee"})
    {:ok, general} = Chat.get_room(scope(sam), "general")
    push = FakePush.start()
    {_device, browser} = FakePush.subscribe(push, lee)
    {agent, _token} = agent_fixture(sam, %{name: "Claude", rooms: [general]})

    %{
      conn: sign_in_member(conn, lee),
      owner: owner,
      sam: sam,
      lee: lee,
      agent: agent,
      general: general,
      browser: browser
    }
  end

  defp ask(conn, cursor, headers \\ [{"x-techat-desktop", "1"}]) do
    path =
      if cursor, do: ~p"/desktop/notifications?after=#{cursor}", else: ~p"/desktop/notifications"

    headers
    |> Enum.reduce(conn, fn {k, v}, conn -> put_req_header(conn, k, v) end)
    |> get(path)
  end

  defp feed(conn, cursor \\ nil), do: conn |> ask(cursor) |> json_response(200)

  defp post_message(member, room, attrs) do
    {:ok, message} = Chat.create_message(scope(member), room, attrs)
    message
  end

  # What Web Push did for Lee with one event: the payload it sent, or the
  # reason it sent none (nil when Lee was no target).
  defp lee_push(lee, browser) do
    assert_receive {:push_done, outcome}, 5_000

    case List.keyfind(outcome, lee.id, 0) do
      {_, _kind, {:queued, _conversation}} ->
        assert_receive {:push_request, request}, 5_000
        lee_id = lee.id
        assert_receive {:push_sent, ^lee_id, _conversation, [201]}, 5_000
        {:sent, FakePush.open(request, browser)}

      {_, _kind, reason} ->
        reason

      nil ->
        nil
    end
  end

  defp event(:message, %{sam: sam, general: general}),
    do: post_message(sam, general, %{"body" => "The build is green."})

  defp event(:mention, %{sam: sam, general: general}),
    do: post_message(sam, general, %{"body" => "@Lee the build is green."})

  defp event(:asked, %{agent: agent, lee: lee, general: general}) do
    {:ok, _} = Questions.ask(scope(agent), general, %{"body" => "Ship it?", "to" => lee.id})
  end

  defp event(:reply_in_thread, %{sam: sam, general: general, parent: parent}),
    do: post_message(sam, general, %{"body" => "A detail.", "parent_id" => parent.id})

  defp event(:mention_in_thread, %{sam: sam, general: general, parent: parent}),
    do: post_message(sam, general, %{"body" => "@Lee a detail.", "parent_id" => parent.id})

  for level <- ["everything", "all", "mentions", "muted"],
      kind <- [:message, :mention, :asked, :reply_in_thread, :mention_in_thread] do
    @level level
    @kind kind

    @tag :push
    test "#{level}: #{kind} gives what the push decision gives", context do
      %{conn: conn, lee: lee, sam: sam, general: general, browser: browser} = context
      parent = post_message(sam, general, %{"body" => "The plan"})
      _ = lee_push(lee, browser)
      {:ok, _} = Chat.set_notification_level(scope(lee), general, @level)
      %{"cursor" => cursor} = feed(conn)

      event(@kind, Map.put(context, :parent, parent))
      push = lee_push(lee, browser)
      %{"items" => items} = feed(conn, cursor)

      # A mention is pushed at every level but muted: the table is not empty.
      if @kind == :mention, do: assert(match?({:sent, _}, push) == (@level != "muted"))

      case push do
        {:sent, payload} ->
          assert [item] = items

          assert Map.take(item, ["title", "body", "url", "tag"]) ==
                   Map.take(payload, ["title", "body", "url", "tag"])

          assert item["room"] == general.slug

        _not_sent ->
          assert items == [], "pushed #{inspect(push)}, but the feed gave #{inspect(items)}"
      end
    end
  end

  @tag :push
  test "a direct message, with its text hidden as the push hides it",
       %{conn: conn, lee: lee, sam: sam, browser: browser} do
    {:ok, _} = Techat.Push.update_settings(scope(lee), %{"show_text" => "false"})
    {:ok, dm} = Chat.start_direct(scope(sam), [lee.id])
    %{"cursor" => cursor} = feed(conn)

    post_message(sam, dm, %{"body" => "A secret"})
    assert {:sent, payload} = lee_push(lee, browser)

    assert [item] = feed(conn, cursor)["items"]
    assert item["title"] == payload["title"]
    assert item["body"] == payload["body"]
    assert item["body"] == "New direct message"
    assert item["url"] == payload["url"]
    assert item["thread"] == nil
  end

  @tag :push
  test "a question waiting on Lee comes through in a muted room",
       %{conn: conn, lee: lee, general: general, browser: browser} = context do
    {:ok, _} = Chat.set_notification_level(scope(lee), general, "muted")
    %{"cursor" => cursor} = feed(conn)

    event(:asked, context)
    assert {:sent, payload} = lee_push(lee, browser)
    assert [item] = feed(conn, cursor)["items"]
    assert item["title"] == "Claude · Sam is waiting on you"
    assert item["url"] == payload["url"]
  end

  test "a reply only in its thread names the thread to compare with the screen",
       %{conn: conn, sam: sam, general: general} do
    parent = post_message(sam, general, %{"body" => "The plan"})
    %{"cursor" => cursor} = feed(conn)
    post_message(sam, general, %{"body" => "@Lee a detail.", "parent_id" => parent.id})

    assert [%{"thread" => thread, "room" => "general"}] = feed(conn, cursor)["items"]
    assert thread == parent.id
  end

  test "the cursor never repeats or skips a message, with one arriving between calls",
       %{conn: conn, sam: sam, general: general} do
    %{"cursor" => start} = feed(conn)
    one = post_message(sam, general, %{"body" => "@Lee one"})
    %{"items" => first, "cursor" => after_one} = feed(conn, start)
    two = post_message(sam, general, %{"body" => "@Lee two"})
    post_message(sam, general, %{"body" => "Not for Lee"})
    %{"items" => second, "cursor" => after_two} = feed(conn, after_one)
    %{"items" => third, "cursor" => after_three} = feed(conn, after_two)

    assert Enum.map(first, & &1["id"]) == ["message-#{one.id}"]
    assert Enum.map(second, & &1["id"]) == ["message-#{two.id}"]
    assert third == []
    assert after_three == after_two
  end

  test "a long gap comes in batches, none repeated or skipped",
       %{conn: conn, lee: lee, sam: sam, general: general} do
    {:ok, _} = Chat.set_notification_level(scope(lee), general, "everything")
    %{"cursor" => start} = feed(conn)
    count = Techat.Push.DesktopFeed.batch() + 5
    many_messages(sam, general, count)

    %{"items" => first, "cursor" => middle} = feed(conn, start)
    %{"items" => second, "cursor" => _end} = feed(conn, middle)

    ids = Enum.map(first ++ second, & &1["id"])
    assert length(first) == Techat.Push.DesktopFeed.batch()
    assert length(ids) == count
    assert ids == Enum.uniq(ids)
  end

  test "without a cursor, starts from now", %{conn: conn, sam: sam, general: general} do
    post_message(sam, general, %{"body" => "@Lee before"})
    assert %{"items" => [], "cursor" => cursor} = feed(conn)
    assert is_integer(cursor)
    assert %{"items" => []} = feed(conn, "nonsense")
  end

  # Messages saved before the window, as after a computer's sleep.
  defp age(messages, seconds) do
    ids = Enum.map(messages, & &1.id)
    at = DateTime.add(DateTime.utc_now(), -seconds, :second)
    Repo.update_all(from(m in Chat.Message, where: m.id in ^ids), set: [inserted_at: at])
  end

  test "after a gap, old messages are counted, not replayed, and the cursor moves to now",
       %{conn: conn, sam: sam, general: general} do
    %{"cursor" => cursor} = feed(conn)

    old =
      for n <- 1..3, do: post_message(sam, general, %{"body" => "@Lee while away #{n}"})

    post_message(sam, general, %{"body" => "Not for Lee"})
    age(old, 10 * 60)
    fresh = post_message(sam, general, %{"body" => "@Lee back now"})

    answer = feed(conn, cursor)
    assert Enum.map(answer["items"], & &1["id"]) == ["message-#{fresh.id}"]
    assert answer["skipped"] == 3
    assert answer["skipped_more"] == false
    assert answer["cursor"] == fresh.id

    assert %{"items" => [], "skipped" => 0} = feed(conn, answer["cursor"])
  end

  test "a message just inside the window still comes as an item",
       %{conn: conn, sam: sam, general: general} do
    %{"cursor" => cursor} = feed(conn)
    message = post_message(sam, general, %{"body" => "@Lee a minute ago"})
    age([message], Techat.Push.DesktopFeed.window_seconds() - 30)

    assert %{"items" => [%{"id" => id}], "skipped" => 0} = feed(conn, cursor)
    assert id == "message-#{message.id}"
  end

  test "a long gap counts at most so many and says there were more",
       %{conn: conn, lee: lee, sam: sam, general: general} do
    {:ok, _} = Chat.set_notification_level(scope(lee), general, "everything")
    %{"cursor" => cursor} = feed(conn)
    count = Techat.Push.DesktopFeed.skip_counted() + 5
    many_messages(sam, general, count)

    Repo.update_all(from(m in Chat.Message, where: m.id > ^cursor),
      set: [inserted_at: DateTime.add(DateTime.utc_now(), -3600, :second)]
    )

    answer = feed(conn, cursor)
    assert answer["items"] == []
    assert answer["skipped"] == Techat.Push.DesktopFeed.skip_counted()
    assert answer["skipped_more"] == true
    assert answer["cursor"] > cursor
    assert %{"items" => [], "skipped" => 0} = feed(conn, answer["cursor"])
  end

  test "a cursor that is not a message id starts from now, never an error",
       %{conn: conn, sam: sam, general: general} do
    post_message(sam, general, %{"body" => "@Lee hello"})

    for bad <- ["99999999999999999999999", "9223372036854775808", "-1", "1e3", "01", "abc", ""] do
      assert %{"items" => [], "cursor" => cursor} = feed(conn, bad), "after=#{bad}"
      assert is_integer(cursor)
    end
  end

  test "asking neither extends the session nor counts as activity", %{conn: conn} do
    token = get_session(conn, :member_token)
    long_ago = DateTime.add(DateTime.utc_now(:second), -10 * 24 * 3600, :second)

    Repo.update_all(
      from(t in Techat.Accounts.MemberToken, where: t.token == ^token),
      set: [used_at: long_ago, last_active_at: long_ago]
    )

    # The test's own session is written once; the next ask carries the
    # cookie as a browser does, and gets none back.
    first = ask(conn, nil)
    assert json_response(first, 200)
    asked = first |> recycle() |> ask(nil)
    assert json_response(asked, 200)
    assert get_resp_header(asked, "set-cookie") == []

    session = Repo.get_by!(Techat.Accounts.MemberToken, token: token)
    assert session.used_at == long_ago
    assert session.last_active_at == long_ago
  end

  test "a guest sees only their own rooms' items", %{sam: sam, general: general} do
    side = room_fixture(sam, %{name: "Side", kind: "private"})
    guest = guest_fixture([side], %{name: "Gus"})
    {:ok, _} = Chat.set_notification_level(scope(guest), side, "everything")
    conn = sign_in_member(build_conn(), guest)
    %{"cursor" => cursor} = feed(conn)

    post_message(sam, general, %{"body" => "@Gus are you there?"})
    post_message(sam, general, %{"body" => "Open room news"})
    in_side = post_message(sam, side, %{"body" => "Side news"})

    assert [%{"id" => id, "room" => room}] = feed(conn, cursor)["items"]
    assert id == "message-#{in_side.id}"
    assert room == side.slug
  end

  test "answers nothing when signed out", %{sam: sam, general: general} do
    post_message(sam, general, %{"body" => "@Lee hello"})
    conn = ask(build_conn(), 0)
    assert response(conn, 401) == ""
  end

  # The feed is the session's alone: a bearer token, a person's or an
  # agent's, or a signed file address's token gets nothing from it.
  test "answers nothing to a token without a session",
       %{lee: lee, sam: sam, general: general} do
    {:ok, _record, pat} =
      Techat.Accounts.PersonalTokens.add_token(scope(lee), %{
        "name" => "laptop",
        "scopes" => ["read", "write"]
      })

    {_agent, agent_token} = agent_fixture(lee, %{name: "Helper", rooms: [general]})
    post_message(sam, general, %{"body" => "@Lee hello"})

    for token <- [pat, agent_token] do
      conn =
        ask(build_conn(), 0, [{"x-techat-desktop", "1"}, {"authorization", "Bearer #{token}"}])

      assert response(conn, 401) == ""
    end

    {:ok, token_scope} = TechatWeb.Api.AgentAuth.authenticate_token(pat)
    token_scope = %{token_scope | credential: TechatWeb.Api.AgentAuth.credential(pat)}
    # Signing names a file id only; the feed must ignore the token either way.
    address = TechatWeb.Api.FileAddress.url(1, token_scope)
    assert address =~ "/api/files/1/download?token="

    signed =
      address |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("token")

    for path <- [
          ~p"/desktop/notifications?after=0&token=#{signed}",
          ~p"/desktop/notifications?token=#{signed}"
        ] do
      conn = build_conn() |> put_req_header("x-techat-desktop", "1") |> get(path)
      assert response(conn, 401) == ""
    end
  end

  test "answers nothing once the person is deactivated",
       %{conn: conn, owner: owner, lee: lee, sam: sam, general: general} do
    %{"cursor" => cursor} = feed(conn)
    post_message(sam, general, %{"body" => "@Lee hello"})
    {:ok, _} = Techat.Accounts.Admin.deactivate_member(scope(owner), lee.id)

    assert response(ask(conn, cursor), 401) == ""
  end

  test "refuses another site", %{conn: conn} do
    assert response(ask(conn, 0, []), 403) == ""

    wrong_origin = [{"x-techat-desktop", "1"}, {"origin", "https://evil.example"}]
    assert response(ask(conn, 0, wrong_origin), 403) == ""

    cross_site = [{"x-techat-desktop", "1"}, {"sec-fetch-site", "cross-site"}]
    assert response(ask(conn, 0, cross_site), 403) == ""

    own = [
      {"x-techat-desktop", "1"},
      {"origin", TechatWeb.Endpoint.url()},
      {"sec-fetch-site", "same-origin"}
    ]

    assert %{"items" => []} = conn |> ask(0, own) |> json_response(200)
  end

  test "is never cached", %{conn: conn} do
    conn = ask(conn, nil)
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    assert [type] = get_resp_header(conn, "content-type")
    assert type =~ "application/json"
  end

  test "answers what it answers to anyone, whatever the request accepts", %{conn: conn} do
    html = [{"accept", "text/html"}]
    assert response(ask(conn, nil, html), 403) == ""

    assert %{"items" => []} =
             conn |> ask(0, [{"x-techat-desktop", "1"} | html]) |> json_response(200)

    assert response(ask(build_conn(), nil, [{"x-techat-desktop", "1"} | html]), 401) == ""
  end

  test "is rate-limited per session", %{conn: conn, lee: lee} do
    for _ <- 1..30, do: assert(response(ask(conn, nil), 200))
    assert response(ask(conn, nil), 429) == ""

    # Another session of the same person has its own count.
    assert response(ask(sign_in_member(build_conn(), lee), nil), 200)
  end

  test "a message removed before the app asks is not shown",
       %{conn: conn, sam: sam, general: general} do
    %{"cursor" => cursor} = feed(conn)
    message = post_message(sam, general, %{"body" => "@Lee oops"})

    Repo.update_all(from(m in Chat.Message, where: m.id == ^message.id),
      set: [deleted_at: DateTime.utc_now(:second)]
    )

    assert feed(conn, cursor)["items"] == []
  end
end
