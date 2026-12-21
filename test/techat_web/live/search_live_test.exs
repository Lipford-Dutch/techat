defmodule TechatWeb.SearchLiveTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Techat.Chat
  alias Techat.Accounts.Scope

  setup %{conn: conn} do
    owner_fixture(%{"name" => "Olive Owner"})
    sam = member_fixture(%{"name" => "Sam Taylor"})
    rae = member_fixture(%{"name" => "Rae Lee"})
    room = room_fixture(sam, %{name: "Plans"})
    {:ok, _} = Chat.join_room(Scope.for_member(rae), room.id)

    %{sam: sam, rae: rae, room: room, conn: sign_in_member(conn, rae)}
  end

  describe "the page" do
    test "signed out goes to sign-in", %{room: _room} do
      conn = get(Phoenix.ConnTest.build_conn(), ~p"/search?q=hello")
      assert redirected_to(conn) == ~p"/sign-in"
    end

    test "is not stored, and with no words says what to type", %{conn: conn} do
      conn = get(conn, ~p"/search")
      assert html_response(conn, 200) =~ "Type the words to look for"
      assert get_resp_header(conn, "cache-control") |> Enum.any?(&(&1 =~ "no-store"))
    end

    test "is reachable from the sidebar, and the / key is wired to that link", %{conn: conn} do
      {:ok, view, html} = live(conn, ~p"/search")

      assert has_element?(view, "#sidebar a#search-link[href='/search'][aria-keyshortcuts='/']")
      assert html =~ ~s(phx-hook="TechatWeb.Layouts.SearchKey")
      assert has_element?(view, "#search-form input#search-q[type=search][name=q]")
    end

    test "with no words its box takes focus when the page opens (the / key lands there)", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/search")
      assert has_element?(view, "#search-q[phx-mounted*=focus]")

      {:ok, view, _html} = live(conn, ~p"/search?q=hello")
      refute has_element?(view, "#search-q[phx-mounted]")
    end

    test "shows results as message groups with the room, the time and marked words", %{
      conn: conn,
      sam: sam,
      room: room
    } do
      message = message_fixture(sam, room, "The Café menu is ready")
      message_fixture(sam, room, "unrelated")

      {:ok, view, _} = live(conn, ~p"/search?q=CAFE+menu")

      assert has_element?(view, "#results #result-#{message.id}", "Sam Taylor")
      assert has_element?(view, "#result-#{message.id}", "# Plans")
      assert has_element?(view, "#result-#{message.id} mark", "Café")
      assert has_element?(view, "#result-#{message.id} mark", "menu")
      assert has_element?(view, "#result-#{message.id} time[datetime][title]")
      refute has_element?(view, "#results li", "unrelated")

      assert has_element?(
               view,
               "#result-#{message.id} a[href='/rooms/#{room.slug}?at=#{message.id}']",
               "Open in room"
             )
    end

    test "text that looks like HTML is shown escaped, with the match still marked", %{
      conn: conn,
      sam: sam,
      room: room
    } do
      message_fixture(sam, room, "<script>alert(1)</script> <img src=x onerror=alert(2)>")

      html = conn |> get(~p"/search?q=alert") |> html_response(200)

      assert html =~ "&lt;script&gt;<mark>alert</mark>(1)&lt;/script&gt;"
      refute html =~ "<script>alert"
      refute html =~ "<img src=x"

      {:ok, view, _} = live(conn, ~p"/search?q=alert")
      assert has_element?(view, "#results mark", "alert")
    end

    test "a private room of someone else never shows", %{conn: conn, sam: sam} do
      secret = room_fixture(sam, %{kind: "private", name: "Secret"})
      message_fixture(sam, secret, "classified budget")

      {:ok, view, _} = live(conn, ~p"/search?q=classified")
      refute has_element?(view, "#results")
      assert has_element?(view, "#search-empty")
      refute render(view) =~ "Secret"
    end

    test "a search with no match says so and the typed words are escaped", %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/search?q=%3Cb%3Ezzz")
      assert has_element?(view, "#search-empty", "No messages match")
      assert render(view) =~ "&lt;b&gt;zzz"
      refute render(view) =~ "<b>zzz"
    end

    test "blank, symbol-only and a lone quote answer 200 and say what to type", %{conn: conn} do
      for q <- ["%22", "*", "+++", "-", "%28", "%00", "%E2%80%8B"] do
        conn = get(conn, "/search?q=#{q}")
        assert html_response(conn, 200) =~ "Type a word or a phrase to search for."
      end
    end

    test "FTS5 syntax is just words", %{conn: conn, sam: sam, room: room} do
      message_fixture(sam, room, "alpha beta")

      for q <- [
            "alpha+OR+gamma",
            "NEAR(alpha+beta)",
            "body%3Abeta",
            "alpha*",
            "%22alpha",
            "alpha+%22"
          ] do
        conn = get(conn, "/search?q=#{q}")
        assert conn.status == 200, q
      end

      {:ok, view, _} = live(conn, "/search?q=alpha+OR+gamma")
      refute has_element?(view, "#results")
    end

    test "a very long query says it is too long", %{conn: conn} do
      conn = get(conn, ~p"/search?#{[q: String.duplicate("a", 5_000)]}")
      assert html_response(conn, 200) =~ "That search is too long."
    end

    test "wrong-shaped addresses do not crash", %{conn: conn} do
      for path <- [
            "/search?q[a]=b",
            "/search?q[]=x",
            "/search?room[]=x&from[a]=b",
            "/search?q=hello&page=abc",
            "/search?q=hello&page=-4",
            "/search?q=hello&page=99999999999999999999",
            "/search?q=hello&room=no-such-room",
            "/search?q=hello&from=abc",
            "/search?q=hello&from=99999999999999999999"
          ] do
        assert get(conn, path).status == 200, path
      end
    end

    test "bytes that are not text are refused, never a crash", %{conn: conn} do
      assert_error_sent 400, fn -> get(conn, "/search?q=%FF%FE") end
      assert get(conn, "/search?q=hello&room=%00").status == 200
      assert get(conn, "/search?q=hello&from=%00").status == 200
    end

    test "searching too fast is told to wait", %{conn: conn} do
      Application.put_env(:techat, Techat.Search.SearchLimiter, per_member: 1)
      Techat.Search.SearchLimiter.reset()

      on_exit(fn ->
        Application.put_env(:techat, Techat.Search.SearchLimiter, per_member: 1_000_000)
        Techat.Search.SearchLimiter.reset()
      end)

      assert html_response(get(conn, ~p"/search?q=hello"), 200) =~ "No messages match"
      assert html_response(get(conn, ~p"/search?q=hello"), 200) =~ "You are searching too fast"
    end
  end

  describe "mentions and direct messages" do
    test "a result shows a mention as the chip, with no marks anywhere", %{
      conn: conn,
      sam: sam,
      rae: rae,
      room: room
    } do
      message = message_fixture(sam, room, "thanks @Rae Lee for the budget")

      html = conn |> get(~p"/search?q=budget") |> html_response(200)
      assert html =~ ~s(<span class="mention" data-mention="#{rae.id}">@Rae Lee</span>)
      refute html =~ ~r/[\x{E000}\x{E001}]/u

      # The name is the search; the chip's words are marked, still escaped.
      {:ok, view, _} = live(conn, ~p"/search?q=rae")
      assert has_element?(view, "#result-#{message.id} .mention mark", "Rae")
      refute render(view) =~ ~r/[\x{E000}\x{E001}]/u
    end

    test "a direct message shows the conversation's label and is offered only to its members", %{
      conn: conn,
      sam: sam,
      rae: rae
    } do
      {:ok, dm} = Chat.start_direct(Scope.for_member(sam), [rae.id])
      message = message_fixture(sam, dm, "quokka secrets")
      owner = owner_fixture(%{"name" => "Zed Outsider"})

      # Rae is in it.
      {:ok, view, _} = live(conn, ~p"/search?q=quokka")
      assert has_element?(view, "#result-#{message.id}", "Sam Taylor")
      refute has_element?(view, "#result-#{message.id}", "dm-")
      assert has_element?(view, "#search-room option[value='#{dm.slug}']", "Sam Taylor")

      assert has_element?(
               view,
               "#result-#{message.id} a[href='/rooms/#{dm.slug}?at=#{message.id}']"
             )

      # Someone else finds nothing and is not offered the conversation.
      outsider = sign_in_member(Phoenix.ConnTest.build_conn(), owner)
      {:ok, view, html} = live(outsider, ~p"/search?q=quokka")
      refute has_element?(view, "#results")
      refute html =~ dm.slug
      refute html =~ "Sam Taylor, Rae" or html =~ "quokka secrets"
    end

    test "former members are offered under their own heading", %{conn: conn, sam: sam, room: room} do
      message_fixture(sam, room, "budget from sam")
      owner = owner_fixture(%{"name" => "Zed Owner"})
      leaver = member_fixture(%{"name" => "Lee Gone"})
      {:ok, _} = Chat.join_room(Scope.for_member(leaver), room.id)
      message_fixture(leaver, room, "budget from lee")
      {:ok, _} = Techat.Accounts.Admin.deactivate_member(Scope.for_member(owner), leaver.id)

      {:ok, view, _} = live(conn, ~p"/search?#{[q: "budget", from: leaver.id]}")

      assert has_element?(
               view,
               "#search-from optgroup[label='Former members'] option[selected]",
               "Lee Gone"
             )

      assert has_element?(view, "#results", "budget")
      refute has_element?(view, "#search-from > option", "Lee Gone")
    end
  end

  describe "authors' photos" do
    test "a result shows the author's photo through the avatar, initials under it", %{
      conn: conn,
      sam: sam,
      rae: rae,
      room: room
    } do
      import Techat.UploadsFixtures, only: [png: 0, temp_file: 2]

      {:ok, sam} =
        Techat.Uploads.set_photo(Scope.for_member(sam), sam.id, temp_file(png(), "me.png"))

      message = message_fixture(sam, room, "quokka with a face")
      plain = message_fixture(rae, room, "quokka without")

      {:ok, view, _} = live(conn, ~p"/search?q=quokka")

      assert has_element?(view, "#result-#{message.id} img[src='/photos/#{sam.photo_id}']")
      refute has_element?(view, "#result-#{plain.id} img")
      assert has_element?(view, "#result-#{plain.id} [data-initials='RL']")
    end
  end

  describe "replies" do
    test "a result that is a reply says so and opens its thread at the reply", %{
      conn: conn,
      sam: sam,
      room: room
    } do
      parent = message_fixture(sam, room, "launch plan")

      {:ok, reply} =
        Chat.create_message(Scope.for_member(sam), room, %{
          "body" => "quokka note",
          "parent_id" => parent.id
        })

      plain = message_fixture(sam, room, "quokka in the room")

      {:ok, view, _} = live(conn, ~p"/search?q=quokka")

      assert has_element?(view, "#result-#{reply.id}", "replied to a thread")
      refute has_element?(view, "#result-#{plain.id}", "replied to a thread")

      assert has_element?(
               view,
               "#result-#{reply.id} a[href='/rooms/#{room.slug}/threads/#{parent.id}?at=#{reply.id}']",
               "Open in thread"
             )

      assert has_element?(
               view,
               "#result-#{plain.id} a[href='/rooms/#{room.slug}?at=#{plain.id}']",
               "Open in room"
             )
    end

    test "the thread opens around the reply and marks it", %{conn: conn, sam: sam, room: room} do
      parent = message_fixture(sam, room, "launch plan")

      replies =
        for n <- 1..60 do
          {:ok, reply} =
            Chat.create_message(Scope.for_member(sam), room, %{
              "body" => "reply #{n}",
              "parent_id" => parent.id
            })

          reply
        end

      target = Enum.at(replies, 29)

      {:ok, view, html} =
        live(conn, ~p"/rooms/#{room.slug}/threads/#{parent.id}?#{[at: target.id]}")

      assert html =~ ~s(data-at="#{target.id}")
      assert has_element?(view, "#thread-reply-#{target.id}")
      assert has_element?(view, "#thread-not-latest", "These are older replies.")
      refute has_element?(view, "#thread-reply-#{List.last(replies).id}")

      # New replies are not added after a gap; loading newer ones reaches the end.
      {:ok, fresh} =
        Chat.create_message(Scope.for_member(sam), room, %{
          "body" => "brand new",
          "parent_id" => parent.id
        })

      refute has_element?(view, "#thread-reply-#{fresh.id}")

      view |> element("#thread-not-latest button", "Load newer replies") |> render_click()
      assert has_element?(view, "#thread-reply-#{fresh.id}")
      refute has_element?(view, "#thread-not-latest")
    end

    test "a reply that is not in the thread opens the thread at its latest", %{
      conn: conn,
      sam: sam,
      room: room
    } do
      parent = message_fixture(sam, room, "launch plan")

      {:ok, reply} =
        Chat.create_message(Scope.for_member(sam), room, %{
          "body" => "one",
          "parent_id" => parent.id
        })

      other = message_fixture(sam, room, "not a reply")

      for at <- [other.id, "abc", "0", "99999999999999999999"] do
        {:ok, view, html} = live(conn, ~p"/rooms/#{room.slug}/threads/#{parent.id}?#{[at: at]}")
        refute html =~ "data-at=\"#{other.id}\""
        assert has_element?(view, "#thread-reply-#{reply.id}")
        refute has_element?(view, "#thread-not-latest")
      end
    end
  end

  describe "filters and pages" do
    test "limits by room and by member, from the form", %{
      conn: conn,
      sam: sam,
      rae: rae,
      room: room
    } do
      other = room_fixture(rae, %{name: "Other"})
      in_plans = message_fixture(sam, room, "budget in plans")
      by_rae = message_fixture(rae, other, "budget by rae")

      {:ok, view, _} = live(conn, ~p"/search?q=budget")
      assert has_element?(view, "#result-#{in_plans.id}")
      assert has_element?(view, "#result-#{by_rae.id}")
      assert has_element?(view, "#search-room option", "# Plans")
      assert has_element?(view, "#search-from option", "Sam Taylor")

      view |> form("#search-form", %{q: "budget", room: room.slug, from: ""}) |> render_submit()
      assert_patch(view, ~p"/search?#{[q: "budget", room: room.slug]}")
      assert has_element?(view, "#result-#{in_plans.id}")
      refute has_element?(view, "#result-#{by_rae.id}")
      assert has_element?(view, "#search-room option[selected]", "# Plans")

      view |> form("#search-form", %{q: "budget", room: "", from: rae.id}) |> render_submit()
      assert_patch(view, ~p"/search?#{[q: "budget", from: rae.id]}")
      refute has_element?(view, "#result-#{in_plans.id}")
      assert has_element?(view, "#result-#{by_rae.id}")
    end

    test "a room that cannot be read is not a way in, and looks like one that is not there", %{
      conn: conn,
      sam: sam
    } do
      secret = room_fixture(sam, %{kind: "private", name: "Secret"})
      message_fixture(sam, secret, "classified budget")

      page = fn room ->
        conn |> get(~p"/search?#{[q: "classified", room: room]}") |> html_response(200)
      end

      # Every request has its own session ids and CSRF tokens; nothing else may differ.
      strip =
        &String.replace(
          &1,
          ~r/csrf-token" content="[^"]*"|_csrf_token" value="[^"]*"|data-csrf="[^"]*"|id="phx-[^"]*"|data-phx-(session|static)="[^"]*"/,
          ""
        )

      assert strip.(page.(secret.slug)) == strip.(page.("no-such-room"))
      assert strip.(page.(to_string(secret.id))) == strip.(page.("no-such-room"))
      refute page.(secret.slug) =~ "Secret"
      refute page.(secret.slug) =~ "classified budget"

      {:ok, view, _} = live(conn, ~p"/search?#{[q: "classified", room: secret.slug]}")
      refute has_element?(view, "#results")
    end

    test "pages hold 20 and link to the next", %{conn: conn, sam: sam, room: room} do
      for n <- 1..25, do: message_fixture(sam, room, "common #{n}")

      {:ok, view, _} = live(conn, ~p"/search?q=common")
      assert view |> element("#results") |> render() |> String.split("<li") |> length() == 21
      assert has_element?(view, "#older-results")
      refute has_element?(view, "#newer-results")

      view |> element("#older-results") |> render_click()
      assert_patch(view, ~p"/search?#{[q: "common", page: 2]}")
      assert view |> element("#results") |> render() |> String.split("<li") |> length() == 6
      assert has_element?(view, "#newer-results")
      refute has_element?(view, "#older-results")
    end
  end

  describe "events" do
    test "a hand-made event of the wrong shape changes nothing", %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/search?q=hello")

      for params <- [%{}, %{"q" => %{"a" => 1}}, %{"q" => ["x"], "room" => 5, "from" => nil}] do
        render_hook(view, "search", params)
        assert render(view) =~ "Search messages"
      end

      render_hook(view, "no_such_event", %{"x" => [1]})
      render_hook(view, "search", %{"q" => "again"})
      assert_patch(view, ~p"/search?#{[q: "again"]}")
    end
  end

  test "filter-only results stay scoped", %{conn: conn, sam: sam, room: room} do
    message_fixture(sam, room, "Visible plan")
    message_fixture(sam, room_fixture(sam, %{kind: "private"}), "Hidden plan")
    {:ok, _, html} = live(conn, ~p"/search?#{[q: ~s(from:"Sam Taylor")]}")
    assert html =~ "Visible plan"
    refute html =~ "Hidden plan"
  end

  describe "readable results, synced filters and count" do
    test "results show plain text with highlighted words, no raw Markdown or template indent", %{
      conn: conn,
      sam: sam,
      room: room
    } do
      body = "**Bold** launch\n\n| Col A | Col B |\n|---|---|\n| alpha | beta |"
      message = message_fixture(sam, room, body)

      {:ok, view, _} = live(conn, ~p"/search?q=bold")
      result_html = view |> element("#result-#{message.id} .message-body") |> render()

      assert result_html =~ "<mark>Bold</mark>"
      assert result_html =~ "Col A"
      refute result_html =~ "**"
      refute result_html =~ "|---|"
      refute result_html =~ "whitespace-pre-wrap"
    end

    test "room box is labelled Room, typing in:/from: syncs boxes, choosing a box searches without words, and shows count",
         %{conn: conn, sam: sam, rae: rae, room: room} do
      other = room_fixture(rae, %{name: "Other Room"})
      m1 = message_fixture(sam, room, "budget in plans")
      m2 = message_fixture(rae, other, "budget in other")

      {:ok, view, html} = live(conn, ~p"/search")
      assert html =~ ">Room<"
      refute html =~ "In this room"

      # Choosing a room with no words runs the search immediately.
      view |> form("#search-form", %{room: room.slug}) |> render_change()
      assert_patch(view, ~p"/search?#{[room: room.slug]}")
      assert has_element?(view, "#result-#{m1.id}")
      refute has_element?(view, "#result-#{m2.id}")
      assert has_element?(view, "#search-count", "1 result")

      # Choosing From with no words runs the search immediately.
      view |> form("#search-form", %{room: "", from: rae.id}) |> render_change()
      assert_patch(view, ~p"/search?#{[from: rae.id]}")
      assert has_element?(view, "#result-#{m2.id}")
      refute has_element?(view, "#result-#{m1.id}")
      assert has_element?(view, "#search-count", "1 result")

      # Typing in: and from: sets the matching select boxes.
      {:ok, view, _} = live(conn, ~p"/search?#{[q: ~s(in:"Other Room" from:"Rae Lee")]}")
      assert has_element?(view, "#search-room option[value='#{other.slug}'][selected]")
      assert has_element?(view, "#search-from option[value='#{rae.id}'][selected]")
      assert has_element?(view, "#result-#{m2.id}")
      assert has_element?(view, "#search-count", "1 result")

      # Multiple results show plural count.
      {:ok, view, _} = live(conn, ~p"/search?q=budget")
      assert has_element?(view, "#search-count", "2 results")
    end

    test "an in: filter naming no readable room says No room named …", %{conn: conn, sam: sam} do
      secret = room_fixture(sam, %{kind: "private", name: "Secret Vault"})
      message_fixture(sam, secret, "hidden note")

      {:ok, view, _} = live(conn, ~p"/search?#{[q: ~s(in:"No Such Room")]}")
      assert has_element?(view, "#search-empty", ~s(No room named "No Such Room"))

      {:ok, view, _} = live(conn, ~p"/search?#{[q: ~s(in:"Secret Vault")]}")
      assert has_element?(view, "#search-empty", ~s(No room named "Secret Vault"))
      refute has_element?(view, "#results")
    end
  end
end
