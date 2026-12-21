defmodule TechatWeb.WorkUITest do
  @moduledoc """
  Work requests on screen: "Ask to start" beside Send and on a message,
  the refusal for someone not allowed, the status line (live, always with
  the word), cancel, the Work page, the connectors on the profile and the
  allow-list on the agent's page.
  """
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Techat.{Chat, Repo, Work}
  alias Techat.Accounts.Scope
  alias Techat.Work.Request

  defp scope(member), do: Scope.for_member(member)

  setup %{conn: conn} do
    _owner = owner_fixture(%{"name" => "Olive"})
    sam = member_fixture(%{"name" => "Sam"})
    lee = member_fixture(%{"name" => "Lee"})
    {:ok, general} = Chat.get_room(scope(sam), "general")
    {agent, _token} = agent_fixture(sam, %{name: "Claude", rooms: [general]})

    %{
      sam: sam,
      lee: lee,
      agent: agent,
      general: general,
      sam_conn: sign_in_member(conn, sam),
      lee_conn: sign_in_member(Phoenix.ConnTest.build_conn(), lee)
    }
  end

  describe "asking from the room" do
    test "the composer offers Ask to start to the owner, which posts and queues",
         %{sam_conn: conn, agent: agent} do
      {:ok, view, html} = live(conn, ~p"/rooms/general")
      assert html =~ ~s(id="composer-start")
      assert html =~ ~s(data-startable="[#{agent.id}]")

      view
      |> form("#composer", message: %{body: "@Claude fix the build"})
      |> render_submit(%{"intent" => "start"})

      assert [%Request{status: "queued"} = r] = Repo.all(Request)
      assert r.agent_id == agent.id
      assert has_element?(view, "#work-request-#{r.id}[data-status=queued]", "queued")
    end

    test "a plain send never starts anything", %{sam_conn: conn} do
      {:ok, view, _} = live(conn, ~p"/rooms/general")
      view |> form("#composer", message: %{body: "@Claude fix the build"}) |> render_submit()
      assert Repo.all(Request) == []
    end

    test "Ask to start with no agent mentioned keeps the text and says why",
         %{sam_conn: conn} do
      {:ok, view, _} = live(conn, ~p"/rooms/general")

      html =
        view
        |> form("#composer", message: %{body: "no agent here"})
        |> render_submit(%{"intent" => "start"})

      assert html =~ "Mention exactly one agent"
      assert html =~ "no agent here"
      assert Repo.all(Request) == []
    end

    test "the message action opens the chooser and asks", %{sam_conn: conn, sam: sam, general: g} do
      message = message_fixture(sam, g, "Please look at the flaky test")
      {:ok, view, _} = live(conn, ~p"/rooms/general")

      view
      |> element("#messages button[phx-value-id='#{message.id}'][title='Ask to start']")
      |> render_click()

      assert has_element?(view, "#agent-chooser", "Please look at the flaky test")
      # Each agent is offered as its badge, the first one chosen.
      assert has_element?(view, "#agent-chooser input[type=radio][checked]")
      assert has_element?(view, "#agent-chooser .agent-badge .sr-only", "Agent:")
      view |> form("#agent-chooser") |> render_submit()
      refute has_element?(view, "#agent-chooser")
      assert [%Request{message_id: id}] = Repo.all(Request)
      assert id == message.id
    end

    test "someone not allowed is not offered it, and a hand-sent event is refused in words",
         %{lee_conn: conn, sam: sam, general: g, agent: agent} do
      message = message_fixture(sam, g, "Hello")
      {:ok, view, html} = live(conn, ~p"/rooms/general")
      refute html =~ ~s(id="composer-start")
      refute html =~ "Ask to start"

      html =
        render_hook(view, "ask_to_start", %{
          "message_id" => to_string(message.id),
          "agent_id" => to_string(agent.id)
        })

      assert html =~ "Only Sam can start Claude · Sam. Ask Sam to allow you."

      html =
        render_hook(view, "send", %{"message" => %{"body" => "@Claude go"}, "intent" => "start"})

      assert html =~ "Only Sam can start Claude · Sam. Ask Sam to allow you."
      assert html =~ "@Claude go"
      assert Repo.all(Request) == []
    end

    test "two windows asking at once queue one request", %{sam: sam, general: g, agent: agent} do
      message = message_fixture(sam, g, "Once only")

      views =
        for _ <- 1..2 do
          {:ok, view, _} =
            live(sign_in_member(Phoenix.ConnTest.build_conn(), sam), ~p"/rooms/general")

          view
        end

      views
      |> Enum.map(fn view ->
        Task.async(fn ->
          render_hook(view, "ask_to_start", %{
            "message_id" => to_string(message.id),
            "agent_id" => to_string(agent.id)
          })
        end)
      end)
      |> Enum.each(&Task.await/1)

      assert [_one] = Repo.all(Request)
    end

    test "malformed events do not crash the page", %{sam_conn: conn} do
      {:ok, view, _} = live(conn, ~p"/rooms/general")
      render_hook(view, "ask_to_start", %{"message_id" => %{"x" => 1}, "agent_id" => [1]})
      render_hook(view, "ask_to_start", %{})
      render_hook(view, "choose_agent", %{"id" => ["1"]})
      render_hook(view, "cancel_work", %{"id" => %{}})
      render_hook(view, "cancel_work", %{"id" => "99999999999999999999"})
      assert render(view) =~ "general"
    end
  end

  describe "asking from a thread" do
    test "the thread composer asks; the request's thread is that thread",
         %{sam_conn: conn, sam: sam, general: g, agent: _agent} do
      parent = message_fixture(sam, g, "The release")
      {:ok, view, html} = live(conn, ~p"/rooms/general/threads/#{parent.id}")
      assert html =~ ~s(id="thread-composer-start")

      view
      |> form("#thread-composer", reply: %{body: "@Claude cut it"})
      |> render_submit(%{"intent" => "start"})

      assert [%Request{} = r] = Repo.all(Request)
      assert r.thread_id == parent.id
      refute r.message_id == parent.id
      assert has_element?(view, "#thread-work-request-#{r.id}", "queued")
    end

    test "a refused thread ask keeps the reply and says why",
         %{lee_conn: conn, sam: sam, general: g} do
      parent = message_fixture(sam, g, "The release")
      {:ok, view, html} = live(conn, ~p"/rooms/general/threads/#{parent.id}")
      refute html =~ ~s(id="thread-composer-start")

      html =
        render_hook(view, "thread_send", %{
          "reply" => %{"body" => "@Claude go"},
          "intent" => "start"
        })

      assert html =~ "Only Sam can start Claude · Sam. Ask Sam to allow you."
      assert Repo.all(Request) == []
    end

    test "the action on a reply opens the chooser in the panel",
         %{sam_conn: conn, sam: sam, general: g} do
      parent = message_fixture(sam, g, "The release")

      {:ok, reply} =
        Chat.create_message(scope(sam), g, %{"body" => "Tag it", "parent_id" => parent.id})

      {:ok, view, _} = live(conn, ~p"/rooms/general/threads/#{parent.id}")

      view
      |> element("#thread-replies button[phx-value-id='#{reply.id}'][title='Ask to start']")
      |> render_click()

      assert has_element?(view, "#thread-panel #agent-chooser", "Tag it")
      view |> form("#agent-chooser") |> render_submit()
      assert [%Request{} = r] = Repo.all(Request)
      assert {r.message_id, r.thread_id} == {reply.id, parent.id}
      assert has_element?(view, "#thread-work-request-#{r.id}", "queued")
    end
  end

  describe "the status line" do
    test "updates live for a second client and always carries the word",
         %{sam_conn: conn, lee_conn: lee_conn, sam: sam, general: g, agent: agent} do
      request = request_fixture(sam, g, agent, "Do the thing")
      {:ok, lee_view, _} = live(lee_conn, ~p"/rooms/general")
      line = "#work-request-#{request.id}"

      assert has_element?(
               lee_view,
               "#{line}[data-status=queued] .work-status--queued.text-warning",
               "queued, waiting for Sam's connector"
             )

      # The agent shows as its badge: the icon and the hidden word, never color alone.
      assert has_element?(lee_view, "#{line} .agent-badge", "Claude · Sam")
      assert has_element?(lee_view, "#{line} .agent-badge .sr-only", "Agent:")
      assert has_element?(lee_view, "#{line} .agent-badge [class*=hero-cpu-chip]")
      assert has_element?(lee_view, "#{line} .work-status .sr-only", "Work request:")
      assert has_element?(lee_view, "#{line} .work-status [class*=hero-clock]")

      # Only whoever asked or the owner may cancel.
      refute has_element?(lee_view, "#{line} button", "Cancel")
      {:ok, sam_view, _} = live(conn, ~p"/rooms/general")
      assert has_element?(sam_view, "#{line} button", "Cancel")

      {connector, _token} = connector_fixture(sam)
      {:ok, _r, claim} = Work.take(connector, 0)

      assert has_element?(
               lee_view,
               "#{line}[data-status=queued]",
               "queued"
             )

      refute render(lee_view) =~ "waiting for Sam's connector"

      {:ok, _} = Work.report_started(connector, request.id, claim)

      assert has_element?(
               lee_view,
               "#{line}[data-status=started] .work-status--started.text-warning",
               "started"
             )

      {:ok, _} = Work.report_finished(connector, request.id, claim, 3)

      assert has_element?(
               lee_view,
               "#{line}[data-status=failed] .work-status--failed.text-error",
               "failed: ended with exit status 3"
             )
    end

    test "cancel from the line, and in the thread panel", %{
      sam_conn: conn,
      sam: sam,
      general: g,
      agent: agent
    } do
      request = request_fixture(sam, g, agent)
      {:ok, view, _} = live(conn, ~p"/rooms/general/threads/#{request.message_id}")
      assert has_element?(view, "#thread-work-request-#{request.id}", "queued")
      view |> element("#work-request-#{request.id} button", "Cancel") |> render_click()

      assert has_element?(
               view,
               "#work-request-#{request.id}[data-status=cancelled] .work-status--cancelled.text-ink-muted"
             )

      assert has_element?(view, "#thread-work-request-#{request.id}", "cancelled")
    end
  end

  describe "the Work page" do
    test "lists your requests and your agents', newest first, live",
         %{sam_conn: conn, lee_conn: lee_conn, sam: sam, lee: lee, general: g, agent: agent} do
      {:ok, view, html} = live(lee_conn, ~p"/work")
      assert html =~ "Nothing is running or queued."

      {:ok, _} = Work.allow_starter(scope(sam), agent.id, lee.id)
      request = request_fixture(lee, g, agent, "Lee's request")
      assert has_element?(view, "#work-#{request.id}", "Lee's request")

      {:ok, sam_view, _} = live(conn, ~p"/work")
      assert has_element?(sam_view, "#work-#{request.id}", "asked by Lee")
      sam_view |> element("#work-cancel-#{request.id}") |> render_click()
      refute has_element?(view, "#work-#{request.id}")
      assert has_element?(view, "#work-tab-done", "(1)")
      view |> element("#work-tab-done") |> render_click()
      assert has_element?(view, "#work-#{request.id}", "cancelled")
      assert render_hook(view, "cancel_work", %{"id" => [1]}) =~ "Work"
    end

    test "is not stored", %{sam_conn: conn} do
      conn = get(conn, ~p"/work")
      assert get_resp_header(conn, "cache-control") |> hd() =~ "no-store"
    end

    test "tabs with counts, URL addresses, agent filter, and ended duration", %{
      sam_conn: conn,
      sam: sam,
      general: g,
      agent: agent
    } do
      {other_agent, _} = agent_fixture(sam, %{name: "Codex", rooms: [g]})
      {connector, _} = connector_fixture(sam)

      # One open (queued), one failed, one finished with 4-minute runtime, plus one for other_agent
      open_req = request_fixture(sam, g, agent, "Still queued")
      failed_req = request_fixture(sam, g, agent, "Failing job")
      done_req = request_fixture(sam, g, agent, "Finished job")
      other_req = request_fixture(sam, g, other_agent, "Codex job")

      {:ok, _, c1} = Work.take(connector, 0, [agent.id])
      {:ok, _} = Work.report_started(connector, open_req.id, c1)
      # Re-read: take picks oldest queued; let's transition failed_req and done_req explicitly
      now = DateTime.utc_now(:second)

      Repo.update!(
        Ecto.Changeset.change(failed_req,
          status: "failed",
          reason: "ended with exit status 2",
          started_at: DateTime.add(now, -300),
          ended_at: DateTime.add(now, -60)
        )
      )

      Repo.update!(
        Ecto.Changeset.change(done_req,
          status: "finished",
          started_at: DateTime.add(now, -240),
          ended_at: now
        )
      )

      # Default tab is Open: 2 open (open_req + other_req), 1 failed, 1 done
      {:ok, view, _} = live(conn, ~p"/work")
      assert has_element?(view, "#work-tab-open[aria-current=page]", "(2)")
      assert has_element?(view, "#work-tab-failed", "(1)")
      assert has_element?(view, "#work-tab-done", "(1)")
      assert has_element?(view, "#work-#{open_req.id}")
      assert has_element?(view, "#work-#{other_req.id}")
      refute render(view) =~ "ran 4 minutes"

      # Switch to Failed tab via click -> URL updates to /work?tab=failed
      view |> element("#work-tab-failed") |> render_click()
      assert_patch(view, ~p"/work?tab=failed")
      assert has_element?(view, "#work-#{failed_req.id}", "ran 4 minutes")
      refute has_element?(view, "#work-#{open_req.id}")

      # Switch to Done tab -> URL updates to /work?tab=done
      view |> element("#work-tab-done") |> render_click()
      assert_patch(view, ~p"/work?tab=done")
      assert has_element?(view, "#work-#{done_req.id}", "ran 4 minutes")

      # A 12-hour browser sees 12-hour times on /work while keeping "ran 4 minutes"
      today_1405 = DateTime.new!(Date.utc_today(), ~T[14:05:00], "Etc/UTC")
      Repo.update!(Ecto.Changeset.change(done_req, inserted_at: today_1405))

      {:ok, h12_view, _} =
        conn
        |> put_connect_params(%{"time_zone" => "Etc/UTC", "hour_cycle" => "h12"})
        |> live(~p"/work?tab=done")

      assert has_element?(h12_view, "#work-#{done_req.id} time", "2:05 PM")
      assert has_element?(h12_view, "#work-#{done_req.id}", "ran 4 minutes")

      # Direct load with ?tab=failed&agent=ID filters both list and counts
      {:ok, filtered, _} = live(conn, ~p"/work?tab=failed&agent=#{agent.id}")
      assert has_element?(filtered, "#work-agent-filter", "Claude")
      assert has_element?(filtered, "#work-tab-open", "(1)")
      assert has_element?(filtered, "#work-tab-failed[aria-current=page]", "(1)")
      assert has_element?(filtered, "#work-tab-done", "(1)")
      assert has_element?(filtered, "#work-#{failed_req.id}")

      # Clear agent filter
      filtered |> element("#work-clear-agent") |> render_click()
      assert_patch(filtered, ~p"/work?tab=failed")
      assert has_element?(filtered, "#work-tab-open", "(2)")

      # Empty tab messages
      {:ok, empty_view, _} = live(conn, ~p"/work?tab=failed&agent=#{other_agent.id}")
      assert has_element?(empty_view, "#no-work", "Nothing has failed.")
      empty_view |> element("#work-tab-done") |> render_click()
      assert has_element?(empty_view, "#no-work", "Nothing has finished yet.")
    end

    test "Retry on a failed row: allowed, open-request rule, and refused", %{
      sam_conn: sam_conn,
      lee_conn: lee_conn,
      sam: sam,
      lee: lee,
      general: g,
      agent: agent
    } do
      {:ok, _} = Work.allow_starter(scope(sam), agent.id, lee.id)
      failed = request_fixture(lee, g, agent, "Flaky build")
      now = DateTime.utc_now(:second)

      Repo.update!(
        Ecto.Changeset.change(failed,
          status: "failed",
          reason: "ended with exit status 1",
          started_at: DateTime.add(now, -60),
          ended_at: now
        )
      )

      # Owner retries -> queues a new request for the same message
      {:ok, sam_view, _} = live(sam_conn, ~p"/work?tab=failed")
      assert has_element?(sam_view, "#work-retry-#{failed.id}", "Retry")
      sam_view |> element("#work-retry-#{failed.id}") |> render_click()
      assert has_element?(sam_view, "#work-tab-open", "(1)")
      assert length(Repo.all(Request)) == 2

      # Retrying again while an open request exists for the same agent & message is refused
      html = sam_view |> element("#work-retry-#{failed.id}") |> render_click()
      assert html =~ "That agent already has a request for this message."
      assert length(Repo.all(Request)) == 2

      # Remove Lee's starter permission -> Lee does not see Retry, and hand-sent event is refused
      :ok = Work.remove_starter(scope(sam), agent.id, lee.id)
      {:ok, lee_view, _} = live(lee_conn, ~p"/work?tab=failed")
      refute has_element?(lee_view, "#work-retry-#{failed.id}")

      html = render_hook(lee_view, "retry_work", %{"id" => Integer.to_string(failed.id)})
      assert html =~ "Only Sam can start Claude · Sam. Ask Sam to allow you."
      assert length(Repo.all(Request)) == 2
    end

    test "Done tab pages 50 at a time with Load older", %{
      sam_conn: conn,
      sam: sam,
      general: g,
      agent: agent
    } do
      message = message_fixture(sam, g, "Batch work")
      now = DateTime.utc_now(:second)

      requests =
        for i <- 1..55 do
          %Request{
            agent_id: agent.id,
            requester_id: sam.id,
            room_id: g.id,
            message_id: message.id,
            thread_id: message.id,
            title: "Job #{i}",
            text: "Job #{i}",
            status: "finished",
            started_at: DateTime.add(now, -120),
            ended_at: now
          }
          |> Repo.insert!()
        end

      oldest = hd(requests)
      newest = List.last(requests)

      {:ok, view, _} = live(conn, ~p"/work?tab=done")
      assert has_element?(view, "#work-tab-done", "(55)")
      assert has_element?(view, "#work-#{newest.id}")
      refute has_element?(view, "#work-#{oldest.id}")
      assert has_element?(view, "#load-older-work", "Load older")

      view |> element("#load-older-work") |> render_click()
      assert has_element?(view, "#work-#{oldest.id}")
      refute has_element?(view, "#load-older-work")
    end
  end

  describe "connectors on Connectors and tokens" do
    test "make one (shown once), see when it checked in, revoke it", %{sam_conn: conn} do
      {:ok, view, html} = live(conn, ~p"/settings/tokens")
      assert html =~ "You have no connectors yet."

      html = view |> form("#connector-form", connector: %{name: "Laptop"}) |> render_submit()
      [token] = Regex.run(~r/value="(tcc_[^"]+)"/, html, capture: :all_but_first)
      assert html =~ "This is the only time the token is shown."
      assert has_element?(view, "#new-connector-box.one-time .one-time__row #new-connector-token")
      assert {:ok, _} = Work.authenticate_connector(token)

      {:ok, view, html} = live(conn, ~p"/settings/tokens")
      refute html =~ token
      assert html =~ "Last checked in"
      [c] = Work.list_connectors(scope(Repo.get_by!(Techat.Accounts.Member, name: "Sam")))
      view |> element("#connector-#{c.id} button") |> render_click()
      assert :error = Work.authenticate_connector(token)
      assert render_hook(view, "revoke_connector", %{"id" => %{}}) =~ "Your connectors"
    end
  end

  describe "the allow-list on the agent's page" do
    test "the owner allows and removes; removing cancels their queued request",
         %{sam_conn: conn, lee: lee, general: g, agent: agent} do
      {:ok, view, html} = live(conn, ~p"/agents/#{agent.id}")
      assert html =~ "Who may ask it to start"
      view |> form("#add-starter-form", member_id: lee.id) |> render_submit()
      assert has_element?(view, "#starter-#{lee.id}", "Lee")

      request = request_fixture(lee, g, agent)
      view |> element("#starter-#{lee.id} button") |> render_click()
      refute has_element?(view, "#starter-#{lee.id}")

      assert %{status: "cancelled", reason: "whoever asked may no longer start its agent"} =
               Repo.get!(Request, request.id)

      assert render_hook(view, "allow_starter", %{"member_id" => %{}}) =~ "Claude"
    end

    test "nobody else sees or changes it", %{lee_conn: conn, lee: lee, agent: agent} do
      assert_raise TechatWeb.NotFoundError, fn -> live(conn, ~p"/agents/#{agent.id}") end
      assert {:error, :not_found} = Work.allow_starter(scope(lee), agent.id, lee.id)
    end
  end

  describe "silence status in viewer zone and live redraw on sweep" do
    test "shows silence time in viewer's zone (Asia/Kolkata) in room and on Work page",
         %{sam_conn: conn, sam: sam, general: g, agent: agent} do
      {connector, _} = connector_fixture(sam)
      connector = %{connector | machine: "omarchy"}
      request = request_fixture(sam, g, agent)
      {:ok, _, claim} = Work.take(connector, 0)
      {:ok, _} = Work.report_started(connector, request.id, claim)
      {:ok, with_progress} = Work.report_progress(connector, request.id, claim, "info", "working")

      # Backdate progress_at by 5 minutes so it is silent on initial render.
      silent_at = DateTime.add(with_progress.progress_at, -300)
      Repo.update!(Ecto.Changeset.change(with_progress, progress_at: silent_at))

      expected_time = TechatWeb.Times.short(silent_at, "Asia/Kolkata")
      utc_time = TechatWeb.Times.short(silent_at, "Etc/UTC")
      assert expected_time != utc_time

      {:ok, room_view, _} =
        conn
        |> put_connect_params(%{"time_zone" => "Asia/Kolkata"})
        |> live(~p"/rooms/general")

      assert has_element?(
               room_view,
               "#work-request-#{request.id}",
               "started on omarchy; no word since #{expected_time}"
             )

      {:ok, work_view, _} =
        conn
        |> put_connect_params(%{"time_zone" => "Asia/Kolkata"})
        |> live(~p"/work")

      assert has_element?(
               work_view,
               "#work-#{request.id}",
               "started on omarchy; no word since #{expected_time}"
             )
    end

    test "open page redraws with 'no word since' on sweep without reload, and second sweep does not re-announce",
         %{sam_conn: conn, sam: sam, general: g, agent: agent} do
      {connector, _} = connector_fixture(sam)
      connector = %{connector | machine: "omarchy"}
      request = request_fixture(sam, g, agent)
      {:ok, _, claim} = Work.take(connector, 0)
      {:ok, _} = Work.report_started(connector, request.id, claim)

      {:ok, with_progress} =
        Work.report_progress(connector, request.id, claim, "info", "running tests")

      {:ok, view, _} =
        conn
        |> put_connect_params(%{"time_zone" => "Asia/Kolkata"})
        |> live(~p"/rooms/general")

      assert has_element?(
               view,
               "#work-request-#{request.id}",
               "started on omarchy: running tests"
             )

      Work.subscribe_mine(scope(sam))

      # First sweep past 3 minutes re-announces and updates the open LiveView live.
      Techat.Work.Timeouts.sweep(DateTime.add(with_progress.progress_at, 200))
      id = request.id
      assert_receive {:work_changed, ^id}

      expected_time = TechatWeb.Times.short(with_progress.progress_at, "Asia/Kolkata")

      assert has_element?(
               view,
               "#work-request-#{request.id}",
               "started on omarchy; no word since #{expected_time}"
             )

      # Second sweep does not announce again.
      Techat.Work.Timeouts.sweep(DateTime.add(with_progress.progress_at, 215))
      refute_receive {:work_changed, ^id}, 50
    end
  end
end
