defmodule Techat.WorkTest do
  use Techat.DataCase

  alias Techat.{Chat, Work}
  alias Techat.Accounts.{Agents, Scope}
  alias Techat.Work.Request

  defp scope(member), do: Scope.for_member(member)

  setup do
    owner = owner_fixture(%{name: "Olive"})
    sam = member_fixture(%{name: "Sam"})
    lee = member_fixture(%{name: "Lee"})
    {:ok, general} = Chat.get_room(scope(sam), "general")
    {agent, _token} = agent_fixture(sam, %{name: "Claude", rooms: [general]})
    agent = Repo.preload(agent, :owner)
    %{owner: owner, sam: sam, lee: lee, general: general, agent: agent}
  end

  describe "asking to start" do
    test "the owner asks; the request holds the text, link and thread as asked",
         %{sam: sam, general: g, agent: agent} do
      message = message_fixture(sam, g, "Fix the **sign-in** page\n\nThe button does nothing.")
      {:ok, request} = Work.ask_to_start(scope(sam), message.id, agent.id)

      assert request.status == "queued"
      assert request.thread_id == message.id
      assert request.title == "Fix the **sign-in** page"
      url = TechatWeb.Endpoint.url() <> "/rooms/general/threads/#{message.id}"

      assert request.text ==
               "Fix the **sign-in** page\n\nThe button does nothing.\n\n" <> url

      # A later edit does not change what was asked.
      {:ok, _} = Chat.update_message(scope(sam), message.id, %{"body" => "Something else"})
      assert Repo.get!(Request, request.id).text == request.text
    end

    test "a reply's request belongs to its thread", %{sam: sam, general: g, agent: agent} do
      parent = message_fixture(sam, g, "Parent")

      {:ok, reply} =
        Chat.create_message(scope(sam), g, %{"body" => "Do it", "parent_id" => parent.id})

      {:ok, request} = Work.ask_to_start(scope(sam), reply.id, agent.id)
      assert request.thread_id == parent.id
      assert request.message_id == reply.id
    end

    test "nothing in the request is a path, command, flag or environment value",
         %{sam: sam, general: g, agent: agent} do
      body = "--dangerously-skip-permissions $(rm -rf ~) PATH=/tmp `x` ../../etc"
      request = request_fixture(sam, g, agent, body)
      # The text is the message as typed and the link, nothing added.
      assert String.starts_with?(request.text, body <> "\n\n")
      fields = Map.from_struct(request) |> Map.keys()
      refute Enum.any?(fields, &(&1 in [:command, :path, :folder, :args, :env]))
    end

    test "only the owner may ask unless they allow someone by name",
         %{sam: sam, lee: lee, general: g, agent: agent} do
      message = message_fixture(lee, g, "Please")

      assert {:error, {:not_allowed, refused}} =
               Work.ask_to_start(scope(lee), message.id, agent.id)

      assert refused.owner.name == "Sam"
      assert Repo.aggregate(Request, :count) == 0
      assert Work.startable_agents(scope(lee), g) == []

      {:ok, _} = Work.allow_starter(scope(sam), agent.id, lee.id)
      assert [%{id: id}] = Work.startable_agents(scope(lee), g)
      assert id == agent.id
      assert {:ok, _} = Work.ask_to_start(scope(lee), message.id, agent.id)
    end

    test "only the owner changes the allow-list", %{lee: lee, owner: owner, agent: agent} do
      assert {:error, :not_found} = Work.allow_starter(scope(lee), agent.id, lee.id)
      assert {:error, :not_found} = Work.allow_starter(scope(owner), agent.id, lee.id)
      assert Work.list_starters(scope(owner), agent) == []
    end

    test "the requester and the agent must be in the room, the agent active",
         %{sam: sam, general: g, agent: agent} do
      room = room_fixture(sam, %{name: "Elsewhere"})
      message = message_fixture(sam, room, "Here")

      assert {:error, :agent_not_in_room} = Work.ask_to_start(scope(sam), message.id, agent.id)

      {:ok, _} = Agents.revoke_agent(scope(sam), agent.id)
      message = message_fixture(sam, g, "There")
      assert {:error, :not_found} = Work.ask_to_start(scope(sam), message.id, agent.id)
    end

    test "an agent cannot ask, and a removed message cannot be asked about",
         %{sam: sam, general: g, agent: agent} do
      message = message_fixture(sam, g, "x")
      assert {:error, :not_found} = Work.ask_to_start(scope(agent), message.id, agent.id)
      {:ok, _} = Chat.delete_message(scope(sam), message.id)
      assert {:error, :not_found} = Work.ask_to_start(scope(sam), message.id, agent.id)
    end

    test "asking twice for the same message queues one", %{sam: sam, general: g, agent: agent} do
      message = message_fixture(sam, g, "Once")

      results =
        1..2
        |> Enum.map(fn _ ->
          Task.async(fn -> Work.ask_to_start(scope(sam), message.id, agent.id) end)
        end)
        |> Enum.map(&Task.await/1)

      assert Enum.count(results, &match?({:ok, _}, &1)) == 1
      assert {:error, :already_asked} in results
    end

    test "posting and asking: exactly one agent mentioned, or nothing is posted",
         %{sam: sam, general: g, agent: agent} do
      {:ok, message} = Work.post_and_ask(scope(sam), g, %{"body" => "@Claude go"})
      assert [%Request{status: "queued"} = r] = message.work_requests
      assert r.agent_id == agent.id

      assert {:error, :one_agent} = Work.post_and_ask(scope(sam), g, %{"body" => "no agent"})
      {other, _} = agent_fixture(sam, %{name: "Codex", rooms: [g]})
      assert other

      assert {:error, :one_agent} =
               Work.post_and_ask(scope(sam), g, %{"body" => "@Claude and @Codex"})

      # Only the first post landed.
      {:ok, messages, _} = Chat.list_messages(scope(sam), g)
      assert Enum.map(messages, & &1.body) == ["@Claude go"]
    end

    test "a refused post-and-ask keeps nothing", %{lee: lee, general: g} do
      assert {:error, {:not_allowed, _}} =
               Work.post_and_ask(scope(lee), g, %{"body" => "@Claude go"})

      {:ok, messages, _} = Chat.list_messages(scope(lee), g)
      assert messages == []
    end
  end

  describe "the request's text" do
    test "a mention reads @Name, with no marks or ids", %{sam: sam, general: g, agent: agent} do
      request = request_fixture(sam, g, agent, "Ask @Claude about \u{E000}0\u{E001} it")
      [body, _url] = String.split(request.text, "\n\n")
      assert body == "Ask @Claude about 0 it"
      refute request.text =~ ~r/[\x{E000}\x{E001}]/u
      refute request.text =~ "data-mention"
    end

    test "a file on the message is left out entirely", %{sam: sam, general: g, agent: agent} do
      file = temp_file("secret notes", "plan-secret.txt")

      {:ok, message} =
        Chat.create_message(scope(sam), g, %{"body" => "See the plan"}, [file])

      {:ok, request} = Work.ask_to_start(scope(sam), message.id, agent.id)
      url = TechatWeb.Endpoint.url() <> "/rooms/general/threads/#{message.id}"
      assert request.text == "See the plan\n\n" <> url
      refute request.text =~ "plan-secret"

      {:ok, files_only} =
        Chat.create_message(scope(sam), g, %{"body" => ""}, [temp_file("x", "only.txt")])

      {:ok, request} = Work.ask_to_start(scope(sam), files_only.id, agent.id)
      refute request.text =~ "only.txt"
      assert request.title == "A message with files"
    end
  end

  describe "an agent is in a room only while its owner is" do
    test "the owner leaving cancels the agent's open requests there",
         %{sam: sam, general: g, agent: agent} do
      request = request_fixture(sam, g, agent)
      {:ok, _} = Chat.leave_room(scope(sam), g.id)

      assert %{status: "cancelled", reason: "its agent is no longer in the room"} =
               Repo.get!(Request, request.id)
    end

    test "the owner deactivated cancels, even a started request",
         %{owner: owner, sam: sam, general: g, agent: agent} do
      request = request_fixture(sam, g, agent)
      {connector, _} = connector_fixture(sam)
      {:ok, _, claim} = Work.take(connector, 0)
      {:ok, _} = Work.report_started(connector, request.id, claim)
      {:ok, _} = Techat.Accounts.Admin.deactivate_member(scope(owner), sam.id)

      assert %{status: "cancelled", reason: "its agent was revoked"} =
               Repo.get!(Request, request.id)
    end

    test "the agent removed from the room by the install's owner cancels",
         %{owner: owner, sam: sam, general: g, agent: agent} do
      request = request_fixture(sam, g, agent)
      {:ok, _} = Agents.remove_from_room(scope(owner), agent.id, g.id)

      assert %{status: "cancelled", reason: "its agent is no longer in the room"} =
               Repo.get!(Request, request.id)
    end

    test "an agent left in a room without its owner is stopped and cannot be asked",
         %{sam: sam, lee: lee, general: g, agent: agent} do
      {:ok, _} = Work.allow_starter(scope(sam), agent.id, lee.id)
      request = request_fixture(lee, g, agent)
      # Sam's membership goes without the hook (as a bad write would).
      Repo.delete_all(
        from(m in Techat.Chat.Membership, where: m.room_id == ^g.id and m.member_id == ^sam.id)
      )

      :ok = Work.sweep()

      assert %{status: "cancelled", reason: "its agent is no longer in the room"} =
               Repo.get!(Request, request.id)

      message = message_fixture(lee, g, "again")
      assert {:error, :agent_not_in_room} = Work.ask_to_start(scope(lee), message.id, agent.id)
    end
  end

  describe "an owner leaving a private room" do
    test "takes the agent out: work there stops, an allowed member is refused, nothing reaches the connector",
         %{sam: sam, lee: lee, agent: agent} do
      room = room_fixture(sam, %{name: "Secret", kind: "private"})
      {:ok, _} = Chat.add_member(scope(sam), room.id, lee.id)
      {:ok, _} = Agents.add_to_room(scope(sam), agent.id, room.id)
      {:ok, _} = Work.allow_starter(scope(sam), agent.id, lee.id)
      queued = request_fixture(lee, room, agent, "Read the secret plan")
      {connector, _token} = connector_fixture(sam)

      {:ok, _} = Chat.leave_room(scope(sam), room.id)
      refute agent.id in Enum.map(Chat.list_room_members(scope(lee), room), & &1.id)

      assert %{status: "cancelled", reason: "its agent is no longer in the room"} =
               Repo.get!(Request, queued.id)

      message = message_fixture(lee, room, "Read it anyway")
      assert {:error, reason} = Work.ask_to_start(scope(lee), message.id, agent.id)

      assert TechatWeb.WorkComponents.refusal(reason) ==
               "That agent is not in this room. Its owner can add it."

      assert Work.startable_agents(scope(lee), room) == []
      assert :none = Work.take(connector, 0)
    end
  end

  describe "cancelling" do
    test "whoever asked or the owner cancels while queued or started",
         %{sam: sam, lee: lee, owner: owner, general: g, agent: agent} do
      {:ok, _} = Work.allow_starter(scope(sam), agent.id, lee.id)
      request = request_fixture(lee, g, agent)
      assert {:error, :not_found} = Work.cancel(scope(owner), request.id)
      assert {:ok, %{status: "cancelled", reason: nil}} = Work.cancel(scope(sam), request.id)
      assert {:error, :closed} = Work.cancel(scope(lee), request.id)
    end

    test "taking someone off the allow-list cancels their open requests",
         %{sam: sam, lee: lee, general: g, agent: agent} do
      {:ok, _} = Work.allow_starter(scope(sam), agent.id, lee.id)
      request = request_fixture(lee, g, agent)
      own = request_fixture(sam, g, agent)
      :ok = Work.remove_starter(scope(sam), agent.id, lee.id)

      assert %{status: "cancelled", reason: "whoever asked may no longer start its agent"} =
               Repo.get!(Request, request.id)

      assert Repo.get!(Request, own.id).status == "queued"
    end

    test "losing access cancels with the reason", %{sam: sam, general: g, agent: agent} do
      revoked = request_fixture(sam, g, agent)
      {:ok, _} = Agents.revoke_agent(scope(sam), agent.id)
      assert Repo.get!(Request, revoked.id).reason == "its agent was revoked"
    end

    test "removing the message or the agent from the room cancels",
         %{sam: sam, general: g, agent: agent} do
      request = request_fixture(sam, g, agent)
      {:ok, _} = Chat.delete_message(scope(sam), request.message_id)
      assert Repo.get!(Request, request.id).reason == "its message was removed"

      request = request_fixture(sam, g, agent)
      {:ok, _} = Agents.remove_from_room(scope(sam), agent.id, g.id)
      assert Repo.get!(Request, request.id).reason == "its agent is no longer in the room"
    end
  end

  describe "the status line and the Work page" do
    test "a message carries its requests; a quiet connector is said",
         %{sam: sam, general: g, agent: agent} do
      request = request_fixture(sam, g, agent)
      {:ok, message} = Chat.get_message(scope(sam), request.message_id)
      assert [%Request{connector_quiet?: true}] = message.work_requests

      {_connector, token} = connector_fixture(sam)
      {:ok, _} = Work.authenticate_connector(token)
      {:ok, message} = Chat.get_message(scope(sam), request.message_id)
      assert [%Request{connector_quiet?: false}] = message.work_requests
    end

    test "the Work page lists what you asked and what your agents were asked",
         %{sam: sam, lee: lee, general: g, agent: agent} do
      {:ok, _} = Work.allow_starter(scope(sam), agent.id, lee.id)
      a = request_fixture(lee, g, agent)
      b = request_fixture(sam, g, agent)
      {sam_list, false} = Work.list_tab(scope(sam), "open")
      assert Enum.map(sam_list, & &1.id) == [b.id, a.id]
      {lee_list, false} = Work.list_tab(scope(lee), "open")
      assert Enum.map(lee_list, & &1.id) == [a.id]
    end
  end

  describe "mentions for agents" do
    test "each mention once with the cursor, never from a room the agent left",
         %{sam: sam, general: g, agent: agent} do
      room = room_fixture(sam, %{name: "Side"})
      {:ok, _} = Agents.add_to_room(scope(sam), agent.id, room.id)
      m1 = message_fixture(sam, g, "@Claude first")
      m2 = message_fixture(sam, room, "@Claude second")

      {:ok, found, next, true} = Chat.list_mentions_after(scope(agent), 0, 1)
      assert [{_, %{id: id}}] = found
      assert id == m1.id
      {:ok, [{_, %{id: id2}}], next2, false} = Chat.list_mentions_after(scope(agent), next, 20)
      assert id2 == m2.id
      assert {:ok, [], ^next2, false} = Chat.list_mentions_after(scope(agent), next2, 20)

      # An edit that keeps the mention does not bring it back.
      {:ok, _} = Chat.update_message(scope(sam), m1.id, %{"body" => "@Claude first, edited"})
      assert {:ok, [], _, _} = Chat.list_mentions_after(scope(agent), next2, 20)

      {:ok, _} = Agents.remove_from_room(scope(sam), agent.id, room.id)
      {:ok, all, _, _} = Chat.list_mentions_after(scope(agent), 0, 20)
      assert Enum.map(all, fn {_, m} -> m.id end) == [m1.id]
    end
  end

  describe "queued expiry and silence detection" do
    test "a queued request nobody took within the limit fails with a reason",
         %{sam: sam, general: g, agent: agent} do
      request = request_fixture(sam, g, agent)
      # Still queued at 23 hours
      Work.sweep(DateTime.add(request.inserted_at, 23 * 3600))
      assert Repo.get!(Request, request.id).status == "queued"

      # Fails at 24 hours
      Work.sweep(DateTime.add(request.inserted_at, 24 * 3600))

      assert %{status: "failed", reason: "no connector took it within 24 hours"} =
               Repo.get!(Request, request.id)
    end

    test "queued age shows on the status line", %{sam: sam, general: g, agent: agent} do
      now = ~U[2026-12-21 15:00:00Z]
      request = request_fixture(sam, g, agent)
      three_hours_ago = DateTime.add(now, -3 * 3600)

      r = %{request | agent: agent, inserted_at: three_hours_ago, connector_quiet?: true}

      assert TechatWeb.WorkComponents.state_text(r, now, "Etc/UTC") ==
               "queued 3 hours, waiting for Sam's connector"

      assert TechatWeb.WorkComponents.state_text(%{r | connector_quiet?: false}, now, "Etc/UTC") ==
               "queued 3 hours"
    end

    test "a started request with progress shows silence after 3 intervals and fails after 30 minutes",
         %{sam: sam, general: g, agent: agent} do
      {connector, _} = connector_fixture(sam)
      connector = %{connector | machine: "omarchy"}
      request = request_fixture(sam, g, agent)
      {:ok, _, claim} = Work.take(connector, 0)
      {:ok, started} = Work.report_started(connector, request.id, claim)

      # Connector without progress gets no silence rule after 30 minutes.
      Work.sweep(DateTime.add(started.started_at, 40 * 60))
      assert Repo.get!(Request, request.id).status == "started"

      # Connector reports progress.
      {:ok, with_progress} =
        Work.report_progress(connector, request.id, claim, "info", "running for 2 minutes")

      # Set progress_at to 14:05 UTC for deterministic formatting check.
      at = ~U[2026-12-21 14:05:00Z]
      silent_3m = ~U[2026-12-21 14:08:00Z]

      assert TechatWeb.WorkComponents.state_text(
               %{with_progress | progress_at: at},
               silent_3m,
               "Etc/UTC"
             ) == "started on omarchy; no word since 14:05"

      # Still running at 29 minutes of silence.
      Work.sweep(DateTime.add(with_progress.progress_at, 29 * 60))
      assert Repo.get!(Request, request.id).status == "started"

      # Fails at 30 minutes of silence.
      Work.sweep(DateTime.add(with_progress.progress_at, 30 * 60))

      assert %{status: "failed", reason: "no word from the connector on omarchy for 30 minutes"} =
               Repo.get!(Request, request.id)
    end

    test "an old connector that states no interval is timed at 60 seconds, as before",
         %{sam: sam, general: g, agent: agent} do
      {connector, _} = connector_fixture(sam)
      request = request_fixture(sam, g, agent)
      {:ok, _, claim} = Work.take(connector, 0)
      {:ok, started} = Work.report_started(connector, request.id, claim)
      assert started.progress_interval_seconds == nil
      {:ok, _} = Work.report_progress(connector, request.id, claim, "info", "running")
      at = progress_at!(request)

      Work.sweep(DateTime.add(at, 179))
      assert Repo.get!(Request, request.id).silent_warned_at == nil
      Work.sweep(DateTime.add(at, 180))
      assert Repo.get!(Request, request.id).silent_warned_at != nil
    end

    for interval <- [120, 300] do
      test "a connector reporting every #{interval} seconds on work that runs 10 minutes is never silent",
           %{sam: sam, general: g, agent: agent} do
        interval = unquote(interval)
        {connector, _} = connector_fixture(sam)
        request = request_fixture(sam, g, agent)
        {:ok, _, claim} = Work.take(connector, 0)
        {:ok, started} = Work.report_started(connector, request.id, claim, interval)
        assert started.progress_interval_seconds == interval
        {:ok, _} = Work.report_progress(connector, request.id, claim, "info", "running")
        first = progress_at!(request)

        # A report every interval for 10 minutes; each sweep lands just
        # before the next report, the longest the request is ever quiet.
        # Timed at a fixed 60 s, the request read silent after 180 s.
        for n <- 0..(div(600, interval) - 1) do
          at = DateTime.add(first, n * interval)
          set_progress_at!(request, at)
          quiet = DateTime.add(at, interval - 1)
          Work.sweep(quiet)
          r = Repo.get!(Request, request.id)
          assert r.status == "started"
          assert r.silent_warned_at == nil
          refute TechatWeb.WorkComponents.state_text(r, quiet, "Etc/UTC") =~ "no word"
        end

        {:ok, finished} = Work.report_finished(connector, request.id, claim, 0)
        assert finished.status == "finished"
        assert finished.silent_warned_at == nil
      end
    end

    test "a connector that said 120 seconds and goes quiet is silent after 3 intervals",
         %{sam: sam, general: g, agent: agent} do
      {connector, _} = connector_fixture(sam)
      request = request_fixture(sam, g, agent)
      {:ok, _, claim} = Work.take(connector, 0)
      {:ok, _} = Work.report_started(connector, request.id, claim, 120)
      {:ok, _} = Work.report_progress(connector, request.id, claim, "info", "running")
      at = progress_at!(request)
      r = Repo.get!(Request, request.id)

      refute TechatWeb.WorkComponents.state_text(r, DateTime.add(at, 359), "Etc/UTC") =~
               "no word"

      assert TechatWeb.WorkComponents.state_text(r, DateTime.add(at, 360), "Etc/UTC") =~
               "no word since"

      Work.sweep(DateTime.add(at, 359))
      assert Repo.get!(Request, request.id).silent_warned_at == nil
      Work.sweep(DateTime.add(at, 360))
      assert %{status: "started", silent_warned_at: %DateTime{}} = Repo.get!(Request, request.id)

      # Ten intervals is 20 minutes, under the 30-minute floor.
      Work.sweep(DateTime.add(at, 30 * 60 - 1))
      assert Repo.get!(Request, request.id).status == "started"
      Work.sweep(DateTime.add(at, 30 * 60))

      assert %{status: "failed", reason: "no word from the connector for 30 minutes"} =
               Repo.get!(Request, request.id)
    end

    test "a connector that said 300 seconds fails after ten intervals of silence",
         %{sam: sam, general: g, agent: agent} do
      {connector, _} = connector_fixture(sam)
      request = request_fixture(sam, g, agent)
      {:ok, _, claim} = Work.take(connector, 0)
      {:ok, _} = Work.report_started(connector, request.id, claim, 300)
      {:ok, _} = Work.report_progress(connector, request.id, claim, "info", "running")
      at = progress_at!(request)

      Work.sweep(DateTime.add(at, 899))
      assert Repo.get!(Request, request.id).silent_warned_at == nil
      Work.sweep(DateTime.add(at, 3000 - 1))
      assert %{status: "started", silent_warned_at: %DateTime{}} = Repo.get!(Request, request.id)
      Work.sweep(DateTime.add(at, 3000))

      assert %{status: "failed", reason: "no word from the connector for 50 minutes"} =
               Repo.get!(Request, request.id)
    end
  end

  defp progress_at!(request), do: Repo.get!(Request, request.id).progress_at

  defp set_progress_at!(request, at) do
    {1, _} =
      Repo.update_all(from(r in Request, where: r.id == ^request.id), set: [progress_at: at])
  end

  describe "multi-connector declines" do
    test "no_mapping or agent_not_configured requeues for another recent connector and fails when all decline",
         %{sam: sam, general: g, agent: agent} do
      {_c1, token1} = connector_fixture(sam, "laptop")
      {_c2, token2} = connector_fixture(sam, "desktop")
      {:ok, c1} = Work.authenticate_connector(token1, "laptop")
      {:ok, c2} = Work.authenticate_connector(token2, "desktop")

      request = request_fixture(sam, g, agent)

      # Laptop takes and declines no_mapping -> requeued, not failed.
      {:ok, taken, claim1} = Work.take(c1, 0)
      assert taken.id == request.id
      {:ok, after_decline1} = Work.report_declined(c1, request.id, claim1, "no_mapping")
      assert after_decline1.status == "queued"
      assert is_nil(after_decline1.handed_out_at)

      # Laptop does not receive the same request again.
      assert :none = Work.take(c1, 0)

      # Desktop takes it and can run it.
      {:ok, taken2, claim2} = Work.take(c2, 0)
      assert taken2.id == request.id
      assert {:ok, %{status: "started"}} = Work.report_started(c2, request.id, claim2)

      # Second request: both decline -> fails on the second decline.
      req2 = request_fixture(sam, g, agent)
      {:ok, _, cl1} = Work.take(c1, 0)
      {:ok, %{status: "queued"}} = Work.report_declined(c1, req2.id, cl1, "agent_not_configured")
      {:ok, _, cl2} = Work.take(c2, 0)

      {:ok, %{status: "failed", reason: reason}} =
        Work.report_declined(c2, req2.id, cl2, "no_mapping")

      assert reason =~ "no folder"
    end
  end
end
