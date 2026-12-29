defmodule TechatWeb.AgentsUITest do
  @moduledoc """
  Agents on screen: the badge with text and the ring wherever an agent
  shows, the work label chip, the question card for the person asked and
  for everyone else, the questions page and its count, and the agents
  pages.
  """
  use TechatWeb.ConnCase

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest

  alias Techat.{Chat, Questions}
  alias Techat.Accounts.{Agents, Scope}

  defp scope(member), do: Scope.for_member(member)

  setup %{conn: conn} do
    owner = owner_fixture(%{"name" => "Olive"})
    sam = member_fixture(%{"name" => "Sam"})
    lee = member_fixture(%{"name" => "Lee"})
    {:ok, general} = Chat.get_room(scope(sam), "general")
    {agent, token} = agent_fixture(sam, %{name: "Claude", rooms: [general]})

    %{
      owner: owner,
      sam: sam,
      lee: lee,
      agent: agent,
      token: token,
      general: general,
      sam_conn: sign_in_member(conn, sam),
      lee_conn: sign_in_member(Phoenix.ConnTest.build_conn(), lee),
      owner_conn: sign_in_member(Phoenix.ConnTest.build_conn(), owner)
    }
  end

  describe "the agent badge" do
    test "shows with text and the ring on a message, in the member list and in completion",
         %{lee_conn: conn, agent: agent, general: g} do
      message = message_fixture(agent, g, "Working on it")
      {:ok, view, html} = live(conn, ~p"/rooms/general")

      assert has_element?(view, "#message-#{message.id} .agent-badge", "Claude · Sam")
      assert has_element?(view, "#message-#{message.id} [data-agent=true].ring-secondary")
      assert has_element?(view, "#room-member-#{agent.id} .agent-badge", "Claude · Sam")
      assert has_element?(view, "#room-member-#{agent.id} [data-agent=true]")

      # Completion carries the badge text for the agent, none for people.
      [members] = Regex.run(~r/data-members="([^"]*)"/, html, capture: :all_but_first)
      decoded = members |> String.replace("&quot;", "\"") |> Jason.decode!()
      assert Enum.any?(decoded, &match?(%{"name" => "Claude", "agent" => "Claude · Sam"}, &1))
      refute Enum.any?(decoded, &(&1["name"] == "Sam" and Map.has_key?(&1, "agent")))
    end

    test "a deactivated agent's old messages keep the badge",
         %{lee_conn: conn, sam: sam, agent: agent, general: g} do
      message = message_fixture(agent, g, "Before revoke")
      {:ok, _} = Agents.revoke_agent(scope(sam), agent.id)
      {:ok, view, _} = live(conn, ~p"/rooms/general")
      assert has_element?(view, "#message-#{message.id} .agent-badge", "Claude · Sam")
    end

    test "a person never has the badge", %{lee_conn: conn, sam: sam, general: g} do
      message = message_fixture(sam, g, "From a person")
      {:ok, view, _} = live(conn, ~p"/rooms/general")
      refute has_element?(view, "#message-#{message.id} .agent-badge")
      refute has_element?(view, "#message-#{message.id} [data-agent]")
    end

    test "shows on a thread line's latest replier and on the threads page",
         %{sam_conn: conn, sam: sam, agent: agent, general: g} do
      parent = message_fixture(sam, g, "Parent")

      {:ok, _} =
        Chat.create_message(scope(agent), g, %{"body" => "On it", "parent_id" => parent.id})

      {:ok, view, _} = live(conn, ~p"/rooms/general")
      assert has_element?(view, "#thread-link-#{parent.id} .agent-badge", "Claude · Sam")

      message = message_fixture(agent, g, "Mine")
      {:ok, _} = Chat.create_message(scope(sam), g, %{"body" => "Ok", "parent_id" => message.id})
      {:ok, view, _} = live(conn, ~p"/threads")
      assert has_element?(view, "#thread-#{message.id} .agent-badge", "Claude · Sam")
    end

    test "shows with the work label on a search result",
         %{sam_conn: conn, agent: agent, general: g} do
      {:ok, m} =
        Chat.create_message(scope(agent), g, %{"body" => "wombat found", "work_label" => "zoo"})

      {:ok, view, _} = live(conn, ~p"/search?q=wombat")
      assert has_element?(view, "#result-#{m.id} .agent-badge", "Claude · Sam")
      assert has_element?(view, "#result-#{m.id} .work-label", "zoo")
      assert has_element?(view, "#result-#{m.id} [data-agent=true]")
    end

    test "shows on the mentions page", %{sam_conn: conn, agent: agent, general: g} do
      message_fixture(agent, g, "Done, @Sam")
      {:ok, view, _} = live(conn, ~p"/mentions")
      assert has_element?(view, "#mentions .agent-badge", "Claude · Sam")
    end
  end

  describe "work labels" do
    test "an agent's label shows as a chip", %{lee_conn: conn, agent: agent, general: g} do
      {:ok, m} =
        Chat.create_message(scope(agent), g, %{"body" => "Building", "work_label" => "techat#7"})

      {:ok, view, _} = live(conn, ~p"/rooms/general")
      assert has_element?(view, "#message-#{m.id} .work-label", "techat#7")
    end

    test "two labels from one agent are two groups, each with its chip",
         %{lee_conn: conn, agent: agent, general: g} do
      {:ok, a} = Chat.create_message(scope(agent), g, %{"body" => "A", "work_label" => "repo-a"})
      {:ok, b} = Chat.create_message(scope(agent), g, %{"body" => "B", "work_label" => "repo-b"})
      {:ok, view, _} = live(conn, ~p"/rooms/general")
      assert has_element?(view, "#message-#{a.id} .work-label", "repo-a")
      assert has_element?(view, "#message-#{b.id} .work-label", "repo-b")
    end

    test "a person's post cannot carry a label, even by a hand-sent event",
         %{sam_conn: conn, sam: sam, general: g} do
      {:ok, view, _} = live(conn, ~p"/rooms/general")
      render_hook(view, "send", %{"message" => %{"body" => "Mine", "work_label" => "fake"}})
      render_hook(view, "send", %{"message" => %{"body" => "Mine too"}, "work_label" => "fake"})

      {:ok, messages, _} = Chat.list_messages(scope(sam), g)
      assert Enum.all?(messages, &is_nil(&1.work_label))
      refute render(view) =~ "work-label"
    end
  end

  describe "the question card" do
    test "waits on the person asked, arriving at once while the room is open; others see who",
         %{sam_conn: sam_conn, lee_conn: lee_conn, agent: agent, general: g} do
      {:ok, sam_view, _} = live(sam_conn, ~p"/rooms/general")
      {:ok, lee_view, _} = live(lee_conn, ~p"/rooms/general")

      {:ok, q} = Questions.ask(scope(agent), g, %{"body" => "Ship it?"})
      card = "#question-#{q.message_id}"

      assert has_element?(sam_view, card <> ".bg-waiting-tint", "Waiting on you")
      assert has_element?(sam_view, card <> " .text-warning", "Waiting on you")
      assert has_element?(sam_view, card <> " a", "Answer in thread")
      assert has_element?(sam_view, "#questions-count", "1")

      assert has_element?(lee_view, card, "Waiting on Sam")
      refute has_element?(lee_view, card <> ".bg-waiting-tint")
      refute has_element?(lee_view, card <> " a", "Answer in thread")
      refute has_element?(lee_view, "#questions-count")

      sam_view |> element(card <> " a", "Answer in thread") |> render_click()
      assert_patch(sam_view, ~p"/rooms/general/threads/#{q.message_id}")
      assert has_element?(sam_view, "#thread-question-#{q.message_id}", "Waiting on you")

      sam_view
      |> form("#thread-composer", reply: %{body: "Yes, ship it."})
      |> render_submit()

      assert has_element?(sam_view, card <> " .text-success", "Answered")
      refute has_element?(sam_view, card <> ".bg-waiting-tint")
      assert has_element?(lee_view, card, "Answered")
      refute has_element?(sam_view, "#questions-count")

      assert {:ok, %{status: "answered", answer: %{body: "Yes, ship it."}}} =
               Questions.get_question(scope(agent), q.id)
    end

    test "withdrawn reads Withdrawn", %{lee_conn: conn, agent: agent, general: g} do
      {:ok, q} = Questions.ask(scope(agent), g, %{"body" => "Never mind"})
      {:ok, view, _} = live(conn, ~p"/rooms/general")
      {:ok, _} = Questions.withdraw(scope(agent), q.id)
      assert has_element?(view, "#question-#{q.message_id} .text-ink-muted", "Withdrawn")
    end
  end

  describe "the questions page" do
    test "lists questions waiting on you, oldest first, and updates live",
         %{sam_conn: conn, sam: sam, agent: agent, general: g} do
      {:ok, view, _} = live(conn, ~p"/questions")
      assert has_element?(view, "#no-questions")

      {:ok, first} = Questions.ask(scope(agent), g, %{"body" => "First?"})
      {:ok, second} = Questions.ask(scope(agent), g, %{"body" => "Second?"})

      html = render(view)
      assert html =~ "First?"
      assert :binary.match(html, "First?") < :binary.match(html, "Second?")
      assert has_element?(view, "#questions-count", "2")

      assert has_element?(
               view,
               "#answer-#{first.id}[href='/rooms/general/threads/#{first.message_id}']"
             )

      {:ok, _} =
        Chat.create_message(scope(sam), g, %{"body" => "Yes", "parent_id" => first.message_id})

      refute has_element?(view, "#question-#{first.id}")
      assert has_element?(view, "#question-#{second.id}")
      assert has_element?(view, "#questions-count", "1")
    end

    test "shows nobody else's questions", %{lee_conn: conn, agent: agent, general: g} do
      {:ok, _} = Questions.ask(scope(agent), g, %{"body" => "For Sam"})
      {:ok, view, _} = live(conn, ~p"/questions")
      assert has_element?(view, "#no-questions")
    end

    test "a hand-sent answer cannot dismiss a pending question",
         %{sam_conn: conn, agent: agent, general: g} do
      {:ok, question} = Questions.ask(scope(agent), g, %{"body" => "Ready?"})
      {:ok, view, _} = live(conn, ~p"/questions")

      render_hook(view, "choose_answer", %{
        "message" => to_string(question.message_id),
        "choice" => "Yes"
      })

      assert has_element?(view, "#question-#{question.id}", "Ready?")
      assert {:ok, %{status: "waiting"}} = Questions.get_question(scope(agent), question.id)
    end
  end

  describe "the agents pages" do
    test "adding an agent shows its token once", %{lee_conn: conn} do
      {:ok, view, _} = live(conn, ~p"/agents")
      assert has_element?(view, "#no-agents")

      view |> form("#add-agent-form", agent: %{name: "Helper"}) |> render_submit()
      assert has_element?(view, "#new-token-box", "This is the only time the token is shown.")

      token =
        view
        |> element("#new-token-value")
        |> render()
        |> then(&Regex.run(~r/tca_[A-Za-z0-9_-]{43}/, &1))
        |> hd()

      assert {:ok, %{agent: %{name: "Helper"}}} = Agents.authenticate(token)

      {:ok, again, _} = live(conn, ~p"/agents")
      refute render(again) =~ token
      assert has_element?(again, "#my-agents", "Helper")
    end

    test "a refused name keeps the form and says why", %{lee_conn: conn} do
      {:ok, view, _} = live(conn, ~p"/agents")
      html = view |> form("#add-agent-form", agent: %{name: "   "}) |> render_submit()
      assert html =~ "Enter a name."
      refute has_element?(view, "#new-token-box")
    end

    test "the owner renames it, makes a new token, adds it to a room and removes it, and revokes it",
         %{sam_conn: conn, sam: sam, agent: agent, token: token} do
      room = room_fixture(sam, %{name: "Builds"})
      {:ok, view, _} = live(conn, ~p"/agents/#{agent.id}")

      view |> form("#rename-agent-form", agent: %{name: "Claude Code"}) |> render_submit()
      assert has_element?(view, "h1", "Claude Code")

      view |> element("#new-token") |> render_click()
      assert has_element?(view, "#new-token-box")
      assert Agents.authenticate(token) == :error

      view |> element("#connect-room-#{room.id} input") |> render_click()
      assert has_element?(view, "#connect-room-#{room.id} input[checked]")
      assert {:ok, _} = Chat.get_room(scope(agent), room.slug)

      view |> element("#connect-room-#{room.id} input") |> render_click()
      refute has_element?(view, "#connect-room-#{room.id} input[checked]")
      assert {:error, :not_found} = Chat.get_room(scope(agent), room.slug)

      view |> element("#revoke-agent") |> render_click()
      assert render(view) =~ "Revoked."
      refute has_element?(view, "#new-token")
    end

    test "an HEIC photo for the agent is refused as it is chosen, with one sentence",
         %{sam_conn: conn, agent: agent} do
      {:ok, view, _} = live(conn, ~p"/agents/#{agent.id}")

      input =
        file_input(view, "#agent-photo-form", :photo, [
          %{name: "iphone.heic", content: heic(), type: "image/heic"}
        ])

      render_upload(input, "iphone.heic")
      assert render(view) =~ "iPhone photos in HEIC are not taken yet. Send it as a JPEG."

      html = view |> form("#agent-photo-form") |> render_submit()
      assert html =~ "iPhone photos in HEIC are not taken yet. Send it as a JPEG."
      refute html =~ "This file cannot be a photo."
    end

    test "only rooms the person is in are offered", %{sam_conn: conn, lee: lee, agent: agent} do
      theirs = room_fixture(lee, %{name: "Lee only"})
      {:ok, view, _} = live(conn, ~p"/agents/#{agent.id}")
      refute has_element?(view, "#add-room-form option", "Lee only")

      # And a hand-sent event for it is refused.
      render_hook(view, "add_room", %{"room_id" => Integer.to_string(theirs.id)})
      assert {:error, :not_found} = Chat.get_room(scope(agent), theirs.slug)
    end

    test "a member cannot open or revoke someone else's agent",
         %{lee_conn: conn, agent: agent, token: token} do
      assert_raise TechatWeb.NotFoundError, fn -> live(conn, ~p"/agents/#{agent.id}") end
      {:ok, view, _} = live(conn, ~p"/agents")
      refute render(view) =~ "Claude"
      render_hook(view, "revoke", %{"id" => to_string(agent.id)})
      assert {:ok, %{agent: %{id: id}}} = Agents.authenticate(token)
      assert id == agent.id
    end

    test "an install owner viewing another person's agent cannot manage its name, tokens or private rooms",
         %{owner_conn: conn, sam: sam, agent: agent, token: token} do
      private = room_fixture(sam, %{name: "Sam only", kind: "private"})
      other = room_fixture(sam, %{name: "Also Sam", kind: "private"})
      assert {:ok, _} = Agents.add_to_room(scope(sam), agent.id, private.id)

      assert {:ok, %{photo_id: photo_id}} =
               Techat.Uploads.set_photo(scope(sam), agent.id, temp_file(png(), "agent.png"))

      assert is_integer(photo_id)
      assert {:ok, tokens} = Agents.list_tokens(scope(sam), agent.id)
      {:ok, view, _} = live(conn, ~p"/agents/#{agent.id}")

      render_hook(view, "rename", %{"agent" => %{"name" => "Hijacked"}})
      render_hook(view, "new_token", %{})
      render_hook(view, "add_token", %{"name" => "Extra"})
      render_hook(view, "remove_photo", %{})
      render_hook(view, "save_photo", %{})
      render_hook(view, "add_room", %{"room_id" => to_string(other.id)})
      render_hook(view, "remove_room", %{"room-id" => to_string(private.id)})

      refute has_element?(view, "#new-token-value")
      assert {:ok, ^tokens} = Agents.list_tokens(scope(sam), agent.id)
      assert {:ok, %{agent: %{name: "Claude", photo_id: ^photo_id}}} = Agents.authenticate(token)
      assert {:ok, _} = Chat.get_room(scope(agent), private.slug)
      assert {:error, :not_found} = Chat.get_room(scope(agent), other.slug)
    end

    test "malformed events do not crash the page", %{sam_conn: conn, agent: agent} do
      {:ok, view, _} = live(conn, ~p"/agents/#{agent.id}")

      for {event, params} <- [
            {"rename", %{"agent" => [1, 2]}},
            {"rename", %{"agent" => %{"name" => %{"a" => 1}}}},
            {"add_room", %{"room_id" => %{"x" => 1}}},
            {"add_room", %{}},
            {"remove_room", %{"room-id" => ["1"]}},
            {"revoke", %{"id" => "not-a-number"}},
            {"revoke", %{}},
            {"add", %{"agent" => "x"}},
            {"nonsense", nil}
          ] do
        render_hook(view, event, params || %{})
      end

      assert render(view) =~ "Claude"
    end

    test "the install's owner sees everyone's agents and can revoke any",
         %{owner_conn: conn, agent: agent, token: token} do
      {:ok, view, _} = live(conn, ~p"/agents")
      assert has_element?(view, "#other-agents #agent-#{agent.id}", "Claude · Sam")

      view |> element("#agent-#{agent.id} button", "Revoke") |> render_click()
      assert Agents.authenticate(token) == :error
      assert has_element?(view, "#agent-#{agent.id}", "Revoked")
    end

    test "say when an agent was last active, in the viewer's zone",
         %{sam_conn: conn, sam: sam, agent: agent, general: g} do
      {idle, _} = agent_fixture(sam, %{name: "Idle", rooms: [g]})

      Techat.Repo.update_all(
        from(t in Techat.Accounts.MemberToken, where: t.member_id == ^agent.id),
        set: [used_at: ~U[2026-01-15 23:30:00Z]]
      )

      conn = put_connect_params(conn, %{"time_zone" => "Asia/Tokyo"})
      want = TechatWeb.Times.short(~U[2026-01-15 23:30:00Z], "Asia/Tokyo")

      {:ok, view, _} = live(conn, ~p"/agents")
      assert has_element?(view, "#agent-#{agent.id} time", want)
      assert has_element?(view, "#agent-#{idle.id}", "Not connected yet")

      {:ok, view, _} = live(conn, ~p"/rooms/general")
      assert has_element?(view, "#room-members time", want)
      assert has_element?(view, "#room-members", "Not active yet")

      # A 12-hour browser sees 12-hour "Idle since" on /agents and /agents/:id.
      today_utc = DateTime.new!(Date.utc_today(), ~T[14:05:00], "Etc/UTC")

      Techat.Repo.update_all(
        from(t in Techat.Accounts.MemberToken, where: t.member_id == ^agent.id),
        set: [used_at: today_utc]
      )

      h12_conn = put_connect_params(conn, %{"time_zone" => "Etc/UTC", "hour_cycle" => "h12"})
      {:ok, view, _} = live(h12_conn, ~p"/agents")
      assert has_element?(view, "#agent-#{agent.id}", "Idle since")
      assert has_element?(view, "#agent-#{agent.id} time", "2:05 PM")

      {:ok, detail, _} = live(h12_conn, ~p"/agents/#{agent.id}")
      assert has_element?(detail, "time", "2:05 PM")
    end

    test "the agents page is not stored", %{sam_conn: conn} do
      conn = get(conn, ~p"/agents")
      assert get_resp_header(conn, "cache-control") == ["no-store"]
    end
  end

  test "a files-only parent shows its files on the threads page",
       %{sam_conn: conn, sam: sam, lee: lee, general: g} do
    file = temp_file(png(), "plan.png")
    {:ok, parent} = Chat.create_message(scope(sam), g, %{"body" => ""}, [file])
    {:ok, _} = Chat.create_message(scope(lee), g, %{"body" => "Nice", "parent_id" => parent.id})

    {:ok, view, _} = live(conn, ~p"/threads")
    assert has_element?(view, "#thread-#{parent.id}", "File: plan.png")
  end

  test "add a named token, show it once and retire primary", %{
    sam_conn: conn,
    agent: agent,
    token: first
  } do
    {:ok, view, _} = live(conn, ~p"/agents/#{agent.id}")
    view |> form("#add-token", name: "macbook-air") |> render_submit()
    [second] = Regex.run(~r/tca_[A-Za-z0-9_-]{43}/, render(element(view, "#new-token-value")))
    assert {:ok, %{token_id: id}} = Agents.authenticate(first)
    assert {:ok, %{token_id: next}} = Agents.authenticate(second)
    {:ok, again, html} = live(conn, ~p"/agents/#{agent.id}")
    refute html =~ second
    assert has_element?(again, "#agent-token-#{next}", "macbook-air")
    assert has_element?(again, "#agent-token-#{next} time")
    again |> element("#agent-token-#{id} button") |> render_click()
    refute has_element?(again, "#agent-token-#{id}")
    assert :error = Agents.authenticate(first)
    assert {:ok, _} = Agents.authenticate(second)
  end

  test "room alert agents are labelled on /agents and have no token or room controls", %{
    owner_conn: conn,
    owner: owner
  } do
    ops = room_fixture(owner, %{"name" => "ops"})

    {:ok, hook, _} =
      Techat.RoomAlerts.add_hook(scope(owner), %{"name" => "onq alerts", "room_id" => "#{ops.id}"})

    {:ok, list_view, _} = live(conn, ~p"/agents")

    assert has_element?(
             list_view,
             "#agent-#{hook.agent_id}",
             "Room alert endpoint for #ops; manage on Connections"
           )

    {:ok, detail_view, _html} = live(conn, ~p"/agents/#{hook.agent_id}")

    assert has_element?(
             detail_view,
             "#alert-agent-note",
             "Room alert endpoint for #ops; manage on Connections"
           )

    refute has_element?(detail_view, "#add-token")
    refute has_element?(detail_view, "#agent-rooms")
    refute has_element?(detail_view, "#revoke-agent")
  end

  describe "agents in the sidebar" do
    test "shows Add an agent when you have none and hides other people's agents", %{
      lee_conn: lee_conn,
      agent: agent
    } do
      {:ok, view, _} = live(lee_conn, ~p"/rooms/general")

      assert has_element?(view, "#all-agents-link[href='/agents']")
      assert has_element?(view, "#add-agent-link[href='/agents?add=1']")
      # Both ways to add one go to the same place.
      assert has_element?(view, "#sidebar-add-agent a[href='/agents?add=1']", "Add an agent")
      refute has_element?(view, "#sidebar-agent-#{agent.id}")
    end

    test "shows every agent state in priority order and updates live", %{
      sam_conn: sam_conn,
      sam: sam,
      lee: lee,
      agent: agent,
      token: token,
      general: g
    } do
      {:ok, view, _} = live(sam_conn, ~p"/rooms/general")
      row = "#sidebar-agent-#{agent.id}"

      # 1. Never used token -> not connected
      assert has_element?(view, "#{row}[data-agent-state=not_connected]")
      assert has_element?(view, "#{row} a", "Claude,")
      assert has_element?(view, "#{row} a", "not connected")

      # 2. Authenticate token for the first time -> live update to idle (no state word)
      assert {:ok, _} = Agents.authenticate(token)
      assert has_element?(view, "#{row}[data-agent-state=idle]")
      assert has_element?(view, "#{row} a", "Claude")
      refute has_element?(view, row, "not connected")

      # 3. Agent asks Lee (not its owner) a question -> Sam's sidebar updates live to asking
      {:ok, q} = Questions.ask(scope(agent), g, %{"body" => "Need input?", "to" => lee.id})
      assert has_element?(view, "#{row}[data-agent-state=asking]")
      assert has_element?(view, "#{row} a", "Claude,")
      assert has_element?(view, "#{row} a", "asking")

      # 4. Queued work request wins over asking
      request = request_fixture(sam, g, agent, "Run checks")
      assert has_element?(view, "#{row}[data-agent-state=queued]")
      assert has_element?(view, "#{row} a", "queued")

      # 5. Started work request wins over queued and asking
      {connector, _} = connector_fixture(sam)
      {:ok, _, claim} = Techat.Work.take(connector, 0)
      {:ok, _} = Techat.Work.report_started(connector, request.id, claim)
      assert has_element?(view, "#{row}[data-agent-state=working]")
      assert has_element?(view, "#{row} a", "working")

      # 6. Finishing the request falls back to asking while the question still waits
      {:ok, _} = Techat.Work.report_finished(connector, request.id, claim, 0)
      assert has_element?(view, "#{row}[data-agent-state=asking]")

      # 7. Answering the question returns the agent to idle
      {:ok, _} =
        Chat.create_message(scope(lee), g, %{"body" => "Looks good", "parent_id" => q.message_id})

      assert has_element?(view, "#{row}[data-agent-state=idle]")
      assert has_element?(view, "#{row} a", "Claude")
      refute has_element?(view, "#{row} a", "asking")
    end
  end

  describe "agents page state, connector line, work link, and owner badge" do
    test "shows state in words, See its work link, connector line, and non-repeating badge", %{
      sam_conn: sam_conn,
      owner_conn: owner_conn,
      sam: sam,
      lee: lee,
      agent: agent,
      general: g
    } do
      # No connectors yet, no work yet, not connected yet
      {:ok, view, _} = live(sam_conn, ~p"/agents")
      assert has_element?(view, "#agent-#{agent.id}", "Not connected yet")
      assert has_element?(view, "#agent-#{agent.id}", "No connector yet.")

      assert has_element?(
               view,
               "#agent-#{agent.id} a[href='/settings/tokens']",
               "Connectors and tokens"
             )

      refute has_element?(view, "#agent-work-#{agent.id}")

      # Connector seen 2 minutes ago
      {connector, _} = connector_fixture(sam, "Keith's Omarchy box")
      two_min_ago = DateTime.add(DateTime.utc_now(:second), -125)

      Techat.Repo.update_all(
        from(c in Techat.Work.Connector, where: c.id == ^connector.id),
        set: [last_seen_at: two_min_ago]
      )

      # Waiting question
      {:ok, q} = Questions.ask(scope(agent), g, %{"body" => "Ready?", "to" => lee.id})
      {:ok, view, _} = live(sam_conn, ~p"/agents")
      assert has_element?(view, "#agent-#{agent.id}", "Waiting on Lee to answer")

      assert has_element?(
               view,
               "#agent-#{agent.id}",
               "Connector: Keith's Omarchy box, seen 2 minutes ago"
             )

      # Stale connector (> 5 min ago)
      ten_min_ago = DateTime.add(DateTime.utc_now(:second), -600)

      Techat.Repo.update_all(
        from(c in Techat.Work.Connector, where: c.id == ^connector.id),
        set: [last_seen_at: ten_min_ago]
      )

      # Queued request -> shows "1 request queued" and "See its work"
      request = request_fixture(sam, g, agent, "Build it")
      {:ok, view, _} = live(sam_conn, ~p"/agents")
      assert has_element?(view, "#agent-#{agent.id}", "1 request queued")

      assert has_element?(
               view,
               "#agent-work-#{agent.id}[href='/work?agent=#{agent.id}']",
               "See its work"
             )

      assert has_element?(view, "#agent-#{agent.id}", "No connector seen in the last 5 minutes")

      # Started request -> shows "Working on 1 request"
      {:ok, _, claim} = Techat.Work.take(connector, 0)
      {:ok, _} = Techat.Work.report_started(connector, request.id, claim)
      {:ok, detail, _} = live(sam_conn, ~p"/agents/#{agent.id}")
      assert has_element?(detail, "#agent-owner-badge", "yours")
      refute has_element?(detail, "#agent-owner-badge", "Claude")
      assert render(detail) =~ "Working on 1 request"

      assert has_element?(
               detail,
               "#agent-see-work[href='/work?agent=#{agent.id}']",
               "See its work"
             )

      # Install owner viewing Sam's agent sees owner's name, not agent's name, in badge
      {:ok, owner_detail, _} = live(owner_conn, ~p"/agents/#{agent.id}")
      assert has_element?(owner_detail, "#agent-owner-badge", "Sam")
      refute has_element?(owner_detail, "#agent-owner-badge", "Claude")

      # Close question so teardown is clean
      {:ok, _} = Questions.withdraw(scope(agent), q.id)
    end
  end
end
