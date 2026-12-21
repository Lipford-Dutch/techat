defmodule Techat.RetentionTest do
  use Techat.DataCase

  alias Techat.Accounts.Scope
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
      status: "delivered",
      http_status: 200,
      result_text: "200",
      attempts: 1,
      is_test: false,
      payload: nil,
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
          payload: ~s({"type":"message.created"}),
          inserted_at: over_30d,
          attempted_at: over_30d
        })

      kept =
        insert_webhook_delivery!(webhook, %{
          status: "failed",
          http_status: 500,
          result_text: "answered 500",
          payload: ~s({"type":"message.created"}),
          inserted_at: under_30d,
          attempted_at: under_30d
        })

      assert %{webhooks: %{delivered: 0, failed: 1}} = Sweeper.sweep(now)
      refute Repo.get(WebhookDelivery, expired.id)
      assert Repo.get(WebhookDelivery, kept.id)
    end

    test "deletes in batches when more than batch_size rows qualify",
         %{webhook: webhook, now: now} do
      over_30d = DateTime.add(now, -31 * 86_400, :second)

      for _ <- 1..5 do
        insert_webhook_delivery!(webhook, %{
          status: "failed",
          inserted_at: over_30d,
          attempted_at: over_30d
        })
      end

      assert %{delivered: 0, failed: 5} = Webhooks.Pruning.prune(now, 2)
      assert Repo.aggregate(WebhookDelivery, :count) == 0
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

      assert %{link: %{outbox: 1, receipts: 0, activities: 0}} = Sweeper.sweep(now)
      refute Repo.get(Delivery, expired.id)
      assert Repo.get(Delivery, recent.id)
      assert Repo.get(Delivery, failed_old.id)
    end

    test "prunes receipts older than 30 days and preserves receipts inside the replay window",
         %{conn: conn, general: general, now: now} do
      over_30d = DateTime.add(now, -30 * 86_400 - 1, :second)
      under_30d = DateTime.add(now, -30 * 86_400 + 60, :second)

      expired =
        Repo.insert!(%Receipt{
          connection_id: conn.id,
          event_id: "evt_expired_receipt",
          inserted_at: over_30d
        })

      kept =
        Repo.insert!(%Receipt{
          connection_id: conn.id,
          event_id: "evt_recent_receipt",
          inserted_at: under_30d
        })

      # Also test an active receipt inside the 5-minute replay window: survives sweep and blocks replay.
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

      # Sweep at `now`: expired receipt is pruned, recent & active replay-guard receipts survive.
      assert %{link: %{receipts: 1}} = Sweeper.sweep(now)
      refute Repo.get(Receipt, expired.id)
      assert Repo.get(Receipt, kept.id)
      assert Repo.get_by(Receipt, connection_id: conn.id, event_id: event["id"])

      # Replaying the same event after the sweep is still ignored (no second activity row).
      assert :ok = Events.accept(conn, event)
      assert Repo.aggregate(Activity, :count) == 1
    end

    test "prunes activities older than 90 days beyond each room's newest 20",
         %{general: general, now: now} do
      over_90d = DateTime.add(now, -90 * 86_400 - 1, :second)
      under_90d = DateTime.add(now, -90 * 86_400 + 60, :second)

      # Two old activities beyond newest 20 -> pruned.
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

      # Newest 20 (what the room's Cairn strip shows): even if older than 90 days, all 20 survive.
      newest_20 =
        for i <- 1..20 do
          Repo.insert!(%Activity{
            room_id: general.id,
            event_id: "evt_act_keep_#{i}",
            entry: %{"body" => "keep #{i}"},
            inserted_at: over_90d
          })
        end

      assert %{link: %{outbox: 0, receipts: 0, activities: 2}} = Sweeper.sweep(now)
      refute Repo.get(Activity, old_1.id)
      refute Repo.get(Activity, old_2.id)
      assert Repo.get(Activity, inside_90d.id)

      for a <- newest_20 do
        assert Repo.get(Activity, a.id)
      end
    end
  end
end
