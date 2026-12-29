defmodule Techat.RetentionTest do
  use Techat.DataCase

  alias Techat.Accounts.{MemberToken, Scope, SessionPruning}
  alias Techat.FakePush
  alias Techat.Link.{Activity, Connection, Delivery, Events, Project, Receipt}
  alias Techat.Retention.Sweeper
  alias Techat.Webhooks
  alias Techat.Webhooks.Delivery, as: WebhookDelivery

  setup do
    owner = owner_fixture(%{name: "Olive"})
    scope = Scope.for_member(owner)
    {:ok, general} = Techat.Chat.get_room(scope, "general")

    {:ok, webhook, _secret} =
      Webhooks.add_webhook(scope, %{
        "name" => "onq",
        "url" => "http://127.0.0.1:9/in",
        "allow_private" => true,
        "events" => ["message.created"]
      })

    conn =
      Repo.insert!(%Connection{
        key: "conn_retention_test",
        instance_id: "inst_01JF8Z3K4M5N6P7Q8R9S0T1V2W",
        peer: %{"app" => "cairn", "origin" => "https://cairn.example"},
        granted: %{
          "granted_to_peer" => ["events:write"],
          "granted_by_peer" => ["events:write"]
        },
        digest: :crypto.strong_rand_bytes(32),
        private: false,
        status: "active",
        created_at: DateTime.utc_now() |> DateTime.to_iso8601(),
        updated_at: DateTime.utc_now() |> DateTime.to_iso8601()
      })

    now = ~U[2026-12-21 12:00:00Z]
    %{owner: owner, scope: scope, general: general, webhook: webhook, conn: conn, now: now}
  end

  defp insert_webhook_delivery!(webhook, attrs) do
    defaults = %{
      webhook_id: webhook.id,
      event_id: "msg_" <> Techat.Base58Token.random(16),
      event_type: "message.created",
      subject_type: "message",
      subject_id: 1,
      status: "delivered",
      http_status: 200,
      result_text: "200",
      attempts: 1,
      is_test: false,
      attempted_at: ~U[2026-12-21 12:00:00Z],
      inserted_at: ~U[2026-12-21 12:00:00Z]
    }

    Repo.insert!(struct!(WebhookDelivery, Map.merge(defaults, attrs)))
  end

  describe "webhook deliveries retention" do
    test "prunes delivered rows older than 7 days beyond newest 5, keeps inside limit and newest 5",
         %{webhook: webhook, now: now} do
      over_7d = DateTime.add(now, -7 * 86_400 - 1, :second)
      under_7d = DateTime.add(now, -7 * 86_400 + 60, :second)

      # Oldest two: older than 7 days and beyond newest 5 -> pruned.
      old_1 = insert_webhook_delivery!(webhook, %{inserted_at: over_7d, attempted_at: over_7d})
      old_2 = insert_webhook_delivery!(webhook, %{inserted_at: over_7d, attempted_at: over_7d})

      # Just inside 7 days and beyond newest 5 -> survives.
      recent_old =
        insert_webhook_delivery!(webhook, %{inserted_at: under_7d, attempted_at: under_7d})

      # Newest 5: even if older than 7 days, they survive because Connections shows them.
      newest_five =
        for _ <- 1..5 do
          insert_webhook_delivery!(webhook, %{inserted_at: over_7d, attempted_at: over_7d})
        end

      assert %{webhooks: %{delivered: 2, failed: 0}} = Sweeper.sweep(now)

      refute Repo.get(WebhookDelivery, old_1.id)
      refute Repo.get(WebhookDelivery, old_2.id)
      assert Repo.get(WebhookDelivery, recent_old.id)

      for d <- newest_five do
        assert Repo.get(WebhookDelivery, d.id)
      end
    end

    test "prunes failed rows older than 30 days and keeps ones just inside 30 days",
         %{webhook: webhook, now: now} do
      over_30d = DateTime.add(now, -30 * 86_400 - 1, :second)
      under_30d = DateTime.add(now, -30 * 86_400 + 60, :second)

      expired =
        insert_webhook_delivery!(webhook, %{
          status: "failed",
          http_status: 500,
          result_text: "answered 500",
          inserted_at: over_30d,
          attempted_at: over_30d
        })

      kept =
        insert_webhook_delivery!(webhook, %{
          status: "failed",
          http_status: 500,
          result_text: "answered 500",
          inserted_at: under_30d,
          attempted_at: under_30d
        })

      assert %{webhooks: %{delivered: 0, failed: 1}} = Sweeper.sweep(now)
      refute Repo.get(WebhookDelivery, expired.id)
      assert Repo.get(WebhookDelivery, kept.id)
    end

    test "deletes in batches across multiple webhooks using one boundary per group",
         %{scope: scope, webhook: webhook1, now: now} do
      {:ok, webhook2, _} =
        Webhooks.add_webhook(scope, %{
          "name" => "second",
          "url" => "http://127.0.0.1:9/in2",
          "allow_private" => true,
          "events" => ["message.created"]
        })

      over_7d = DateTime.add(now, -8 * 86_400, :second)

      # 12 old delivered rows per webhook -> 7 pruned, 5 kept per webhook (14 pruned total).
      for w <- [webhook1, webhook2], _ <- 1..12 do
        insert_webhook_delivery!(w, %{inserted_at: over_7d, attempted_at: over_7d})
      end

      assert %{delivered: 14, failed: 0} = Webhooks.Pruning.prune(now, 3)
      assert Repo.aggregate(WebhookDelivery, :count) == 10
    end

    test "walks forward by id across interleaved kept failed rows and pruned delivered rows",
         %{webhook: webhook, now: now} do
      over_7d = DateTime.add(now, -8 * 86_400, :second)
      under_30d = DateTime.add(now, -10 * 86_400, :second)

      # Interleave 10 old delivered rows with 10 kept failed rows, plus 5 newest kept rows.
      for _ <- 1..10 do
        insert_webhook_delivery!(webhook, %{
          status: "delivered",
          inserted_at: over_7d,
          attempted_at: over_7d
        })

        insert_webhook_delivery!(webhook, %{
          status: "failed",
          http_status: 500,
          result_text: "answered 500",
          inserted_at: under_30d,
          attempted_at: under_30d
        })
      end

      for _ <- 1..5 do
        insert_webhook_delivery!(webhook, %{inserted_at: now, attempted_at: now})
      end

      assert %{delivered: 10, failed: 0} = Webhooks.Pruning.prune(now, 3)
      assert Repo.aggregate(WebhookDelivery, :count) == 15
    end
  end

  describe "signed-in devices" do
    defp session!(member, used_at) do
      token = Techat.Accounts.generate_session_token(member)
      session = Repo.get_by!(MemberToken, token: token)
      Repo.update_all(from(t in MemberToken, where: t.id == ^session.id), set: [used_at: used_at])
      {token, session.id}
    end

    # Push services' names resolve to a public address, with no DNS.
    defp allow_push_hosts do
      config = Application.get_env(:techat, Techat.Push, [])
      on_exit(fn -> Application.put_env(:techat, Techat.Push, config) end)

      Application.put_env(
        :techat,
        Techat.Push,
        Keyword.put(config, :resolver, fn _ -> [{93, 184, 215, 14}] end)
      )
    end

    defp device!(member, token, endpoint) do
      {:ok, device} =
        Techat.Push.subscribe(
          Scope.for_member(member),
          FakePush.subscription_params(FakePush.browser(), endpoint),
          token
        )

      device.id
    end

    test "a session unused for 30 days goes, with the device it turned on", %{owner: owner} do
      now = DateTime.utc_now(:second)
      allow_push_hosts()
      {old_token, old} = session!(owner, DateTime.add(now, -30 * 86_400 - 1))
      {token, current} = session!(owner, DateTime.add(now, -30 * 86_400 + 60))
      old_device = device!(owner, old_token, "https://push.example.com/old")
      device = device!(owner, token, "https://push.example.com/current")

      assert %{sessions: %{sessions: 1, resets: 0}} = Sweeper.sweep(now)

      refute Repo.get(MemberToken, old)
      refute Repo.get(Techat.Push.Subscription, old_device)
      assert Repo.get(MemberToken, current)
      assert Repo.get(Techat.Push.Subscription, device)
      assert {_member, _session} = Techat.Accounts.get_member_by_session_token(token)
    end

    test "signing in, the list of devices and the sweep agree to the second", %{owner: owner} do
      # An hour from now, so the real clock decides nothing here.
      now = DateTime.add(DateTime.utc_now(:second), 3_600)

      for {offset, valid?} <- [{-1, false}, {0, false}, {1, true}],
          # A caller's fraction of a second changes nothing.
          now <- [now, %{now | microsecond: {999_999, 6}}] do
        used_at = now |> DateTime.truncate(:second) |> DateTime.add(-30 * 86_400 + offset)
        {_token, session} = session!(owner, used_at)

        made_at = now |> DateTime.truncate(:second) |> DateTime.add(-24 * 3_600 + offset)
        {_encoded, record} = MemberToken.build_reset_token(owner)
        reset = Repo.insert!(%{record | inserted_at: made_at}).id

        live = fn query, id -> Repo.exists?(from(t in query, where: t.id == ^id)) end
        assert {offset, live.(MemberToken.live_sessions(now), session)} == {offset, valid?}
        assert {offset, live.(MemberToken.live_resets(now), reset)} == {offset, valid?}

        SessionPruning.prune(now)
        assert {offset, live.(MemberToken, session)} == {offset, valid?}
        assert {offset, live.(MemberToken, reset)} == {offset, valid?}
      end
    end

    # The same through the functions the pages call. They read the clock
    # themselves, so a try is kept only if it stayed within one second.
    test "at the exact cutoff a session and a reset link are already refused", %{owner: owner} do
      within_a_second = fn try_it, again ->
        now = DateTime.utc_now(:second)
        result = try_it.(now)
        if DateTime.utc_now(:second) == now, do: result, else: again.(try_it, again)
      end

      for {offset, valid?} <- [{-1, false}, {0, false}, {5, true}] do
        result =
          within_a_second.(
            fn now ->
              {token, id} = session!(owner, DateTime.add(now, -30 * 86_400 + offset))
              {encoded, record} = MemberToken.build_reset_token(owner)
              Repo.insert!(%{record | inserted_at: DateTime.add(now, -24 * 3_600 + offset)})
              {:ok, reset} = MemberToken.reset_token_query(encoded)
              listed = Techat.Accounts.list_sessions(Scope.for_member(owner), nil)

              {Techat.Accounts.get_member_by_session_token(token) != nil,
               Enum.any?(listed, &(&1.id == id)), Repo.exists?(reset)}
            end,
            within_a_second
          )

        assert {offset, result} == {offset, {valid?, valid?, valid?}}
      end
    end

    test "signing in again does not bring the device back; turning notifications on does",
         %{owner: owner} do
      allow_push_hosts()
      scope = Scope.for_member(owner)
      now = DateTime.utc_now(:second)
      browser = FakePush.subscription_params(FakePush.browser(), "https://push.example.com/back")

      {old_token, _} = session!(owner, now)
      {:ok, _} = Techat.Push.subscribe(scope, browser, old_token)
      Repo.update_all(MemberToken, set: [used_at: DateTime.add(now, -31 * 86_400)])
      Sweeper.sweep(now)

      # The browser still holds its subscription and offers it to the new session.
      token = Techat.Accounts.generate_session_token(owner)
      assert {:ok, 0} = Techat.Push.adopt_device(scope, token, browser)
      assert Techat.Push.list_devices(scope) == []

      assert {:ok, device} = Techat.Push.subscribe(scope, browser, token)
      assert [%{id: id}] = Techat.Push.list_devices(scope)
      assert id == device.id
      assert device.session_token_id == Techat.Accounts.session_token_id(owner.id, token)
    end

    test "a reset link past its 24 hours goes; a live one and agent tokens stay",
         %{owner: owner, general: general, now: now} do
      {agent, agent_token} = agent_fixture(owner, %{name: "Claude", rooms: [general]})

      # An agent's token never expires, however long it goes unused.
      Repo.update_all(from(t in MemberToken, where: t.member_id == ^agent.id),
        set: [inserted_at: DateTime.add(now, -400 * 86_400), used_at: nil]
      )

      [old, live] =
        for age <- [24 * 3_600 + 1, 24 * 3_600 - 60] do
          {_encoded, record} = MemberToken.build_reset_token(owner)
          Repo.insert!(%{record | inserted_at: DateTime.add(now, -age)}).id
        end

      assert %{sessions: %{resets: 1}} = Sweeper.sweep(now)
      refute Repo.get(MemberToken, old)
      assert Repo.get(MemberToken, live)
      assert {:ok, _} = Techat.Accounts.Agents.authenticate(agent_token)
    end

    test "deletes in batches until none is left", %{owner: owner, now: now} do
      for _ <- 1..7, do: session!(owner, DateTime.add(now, -31 * 86_400))
      assert %{sessions: 7} = SessionPruning.prune(now, 3)
    end
  end

  describe "Link retention" do
    test "prunes delivered outbox rows older than 7 days, keeps recent and undelivered",
         %{conn: conn, now: now} do
      over_7d = DateTime.add(now, -7 * 86_400 - 1, :second) |> DateTime.to_iso8601()
      under_7d = DateTime.add(now, -7 * 86_400 + 60, :second) |> DateTime.to_iso8601()

      expired =
        Repo.insert!(%Delivery{
          connection_id: conn.id,
          event_id: "evt_old_delivered",
          event: %{"id" => "evt_old_delivered"},
          attempts: 1,
          due: nil,
          error: nil,
          attempted_at: over_7d
        })

      recent =
        Repo.insert!(%Delivery{
          connection_id: conn.id,
          event_id: "evt_recent_delivered",
          event: %{"id" => "evt_recent_delivered"},
          attempts: 1,
          due: nil,
          error: nil,
          attempted_at: under_7d
        })

      failed_old =
        Repo.insert!(%Delivery{
          connection_id: conn.id,
          event_id: "evt_old_failed",
          event: %{"id" => "evt_old_failed"},
          attempts: 3,
          due: nil,
          error: "Delivery failed",
          attempted_at: over_7d
        })

      assert %{link: %{outbox: 1, activities: 0}} = Sweeper.sweep(now)
      refute Repo.get(Delivery, expired.id)
      assert Repo.get(Delivery, recent.id)
      assert Repo.get(Delivery, failed_old.id)
    end

    test "never prunes Link receipts, so replaying an event whose activity was pruned posts nothing",
         %{conn: conn, general: general, now: now} do
      Repo.insert!(%Project{
        connection_id: conn.id,
        room_id: general.id,
        project_id: "3",
        url: "https://cairn.example/projects/3",
        archived: false
      })

      event =
        File.read!(
          "test/fixtures/link_v1/fixtures/valid/cairn-techat-events/cairn-card-moved.json"
        )
        |> String.replace("https://cairn.example.com", conn.peer["origin"])
        |> Jason.decode!()
        |> Map.put("id", "evt_01JF91A0000000000000000099")
        |> Map.put("source", %{"app" => "cairn", "instance_id" => conn.instance_id})
        |> Map.put("links", [
          %{
            "app" => "techat",
            "type" => "room",
            "id" => to_string(general.id),
            "url" => Techat.Link.Rooms.room_url(general),
            "instance_id" => Techat.Instance.instance_id(),
            "title" => general.name
          }
        ])

      assert :ok = Events.accept(conn, event)
      assert Repo.aggregate(Activity, :count) == 1
      assert Repo.get_by(Receipt, connection_id: conn.id, event_id: event["id"])

      # Age the original activity past 90 days and add 20 newer ones so the original activity is pruned.
      over_90d = DateTime.add(now, -91 * 86_400, :second)

      Repo.update_all(
        from(a in Activity, where: a.event_id == ^event["id"]),
        set: [inserted_at: over_90d]
      )

      for i <- 1..20 do
        Repo.insert!(%Activity{
          room_id: general.id,
          event_id: "evt_newer_#{i}",
          entry: %{"body" => "newer #{i}"},
          inserted_at: now
        })
      end

      assert %{link: %{activities: 1}} = Sweeper.sweep(now)
      refute Repo.get_by(Activity, event_id: event["id"])
      # The receipt survived even though its activity was pruned.
      assert Repo.get_by(Receipt, connection_id: conn.id, event_id: event["id"])

      # Replaying the same event after its activity was pruned posts nothing.
      assert :ok = Events.accept(conn, event)
      refute Repo.get_by(Activity, event_id: event["id"])
      assert Repo.aggregate(Activity, :count) == 20
    end

    test "prunes activities older than 90 days beyond each room's newest 20 in batches",
         %{owner: owner, general: general, now: now} do
      other_room = room_fixture(owner, %{"name" => "ops"})
      over_90d = DateTime.add(now, -90 * 86_400 - 1, :second)
      under_90d = DateTime.add(now, -90 * 86_400 + 60, :second)

      # Two old activities beyond newest 20 in general -> pruned.
      old_1 =
        Repo.insert!(%Activity{
          room_id: general.id,
          event_id: "evt_act_old_1",
          entry: %{"body" => "old 1"},
          inserted_at: over_90d
        })

      old_2 =
        Repo.insert!(%Activity{
          room_id: general.id,
          event_id: "evt_act_old_2",
          entry: %{"body" => "old 2"},
          inserted_at: over_90d
        })

      # Just inside 90 days and beyond newest 20 -> survives.
      inside_90d =
        Repo.insert!(%Activity{
          room_id: general.id,
          event_id: "evt_act_inside_90d",
          entry: %{"body" => "inside"},
          inserted_at: under_90d
        })

      # Newest 20 in general: even if older than 90 days, all 20 survive.
      newest_20 =
        for i <- 1..20 do
          Repo.insert!(%Activity{
            room_id: general.id,
            event_id: "evt_act_keep_#{i}",
            entry: %{"body" => "keep #{i}"},
            inserted_at: over_90d
          })
        end

      # 25 old activities in other_room -> 5 pruned, 20 survive.
      for i <- 1..25 do
        Repo.insert!(%Activity{
          room_id: other_room.id,
          event_id: "evt_ops_#{i}",
          entry: %{"body" => "ops #{i}"},
          inserted_at: over_90d
        })
      end

      assert %{outbox: 0, activities: 7} = Techat.Link.Pruning.prune(now, 3)
      refute Repo.get(Activity, old_1.id)
      refute Repo.get(Activity, old_2.id)
      assert Repo.get(Activity, inside_90d.id)

      for a <- newest_20 do
        assert Repo.get(Activity, a.id)
      end

      assert Repo.aggregate(from(a in Activity, where: a.room_id == ^other_room.id), :count) == 20
    end
  end
end
