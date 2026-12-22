defmodule TechatWeb.AdminLiveTest do
  use TechatWeb.ConnCase

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Techat.{Instance, RoomAlerts, Webhooks}

  describe "a member who is not the owner" do
    setup :register_and_sign_in_member

    test "gets 404", %{conn: conn} do
      assert_error_sent 404, fn -> get(conn, ~p"/admin") end
      assert_raise TechatWeb.NotFoundError, fn -> live(conn, ~p"/admin") end
    end
  end

  describe "the owner" do
    setup :register_and_sign_in_owner

    test "sees the instance id, and a calm banner after a restore that Resume clears",
         %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/admin")
      assert has_element?(view, "#instance-id", Instance.instance_id())
      refute has_element?(view, "#outbound-paused")

      Instance.pause_outbound("restore")
      {:ok, view, _} = live(conn, ~p"/admin")
      assert has_element?(view, "#outbound-paused", "restored from a backup")

      view |> element("#resume-outbound") |> render_click()
      refute has_element?(view, "#outbound-paused")
      refute Instance.outbound_paused?()

      view |> element("#pause-outbound") |> render_click()

      assert has_element?(
               view,
               "#outbound-paused",
               "Outbound webhooks and push notifications are paused."
             )
    end

    test "the banner appears when a pause happens elsewhere", %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/admin")
      Instance.pause_outbound("manual")
      assert render(view) =~ "Outbound webhooks and push notifications are paused."
    end

    test "adds a webhook, shows its secret once, and removes it", %{conn: conn, scope: scope} do
      {:ok, view, _} = live(conn, ~p"/admin")
      assert has_element?(view, "#no-webhooks")
      view |> element("#add-webhook-toggle") |> render_click()

      view
      |> form("#webhook-form",
        webhook: %{
          "name" => "onq",
          "url" => "http://127.0.0.1:9/in",
          "events" => ["message.created"],
          "allow_private" => "true"
        }
      )
      |> render_submit()

      assert render(element(view, "#new-secret")) =~ ~r/whsec_[A-Za-z0-9+\/=]{44}/
      [webhook] = Webhooks.list_webhooks(scope)
      assert webhook.events == ["message.created"] and webhook.allow_private
      assert has_element?(view, "#webhook-#{webhook.id}", "onq")

      {:ok, fresh, _} = live(conn, ~p"/admin")
      refute has_element?(fresh, "#new-secret")

      view |> element("#webhook-#{webhook.id} button", "Remove") |> render_click()
      assert Webhooks.list_webhooks(scope) == []
    end

    test "a private address without the box checked is refused", %{conn: conn, scope: scope} do
      {:ok, view, _} = live(conn, ~p"/admin")
      view |> element("#add-webhook-toggle") |> render_click()

      html =
        view
        |> form("#webhook-form",
          webhook: %{
            "name" => "lan",
            "url" => "http://10.0.0.5/in",
            "events" => ["message.created"]
          }
        )
        |> render_submit()

      assert html =~ "Use an https address"
      assert Webhooks.list_webhooks(scope) == []
      # The form stays open with its error.
      assert has_element?(view, "#webhook-form")
      assert has_element?(view, "#add-webhook-toggle[aria-expanded=true]")
    end

    test "reads top to bottom: install, apps, webhooks, alerts, then Pause sending",
         %{conn: conn} do
      {:ok, view, html} = live(conn, ~p"/admin")

      positions =
        for marker <-
              ~w(instance-heading connected-apps webhooks-heading alerts-heading pause-heading),
            do: elem(:binary.match(html, marker), 0)

      assert positions == Enum.sort(positions)

      # Each list comes before its button; the forms are closed until asked for.
      for {list, toggle, form} <- [
            {"no-webhooks", "add-webhook-toggle", "#webhook-form"},
            {"no-hooks", "add-hook-toggle", "#hook-form"}
          ] do
        assert elem(:binary.match(html, list), 0) < elem(:binary.match(html, toggle), 0)
        assert has_element?(view, "##{toggle}[aria-expanded=false]")
        refute has_element?(view, form)
      end

      view |> element("#add-hook-toggle") |> render_click()
      assert has_element?(view, "#hook-form")
      assert has_element?(view, "#add-hook-toggle[aria-expanded=true]")
      view |> element("#add-hook-toggle") |> render_click()
      refute has_element?(view, "#hook-form")

      # Each event says what it means.
      view |> element("#add-webhook-toggle") |> render_click()

      assert has_element?(
               view,
               "#webhook-event-message\\.created-means",
               "A message is posted in the room."
             )

      for event <- Techat.Webhooks.Webhook.events() do
        assert render(element(view, "label", event)) =~ ~r/text-ink-muted">\s*\S/
      end

      # Pause sending sits at the bottom with one button, and goes while paused.
      assert has_element?(view, "#pause-sending #pause-outbound")

      assert has_element?(
               view,
               "#pause-sending",
               "Stops outbound webhooks and push notifications until you resume."
             )

      view |> element("#pause-outbound") |> render_click()
      refute has_element?(view, "#pause-sending")
      refute has_element?(view, "#pause-outbound")
      assert has_element?(view, "#outbound-paused #resume-outbound")
      render_hook(view, "toggle_add", %{"form" => %{}})
      render_hook(view, "toggle_add", %{})
      assert Process.alive?(view.pid)
    end

    test "makes a room alert endpoint with its secret and token, and removes it",
         %{conn: conn, scope: scope} do
      {:ok, general} = Techat.Chat.get_room(scope, "general")
      {:ok, view, _} = live(conn, ~p"/admin")
      view |> element("#add-hook-toggle") |> render_click()

      view
      |> form("#hook-form", hook: %{"name" => "onq alerts", "room_id" => "#{general.id}"})
      |> render_submit()

      assert render(element(view, "#new-hook-secret")) =~ "whsec_"
      assert render(element(view, "#new-hook-token")) =~ "tch_"
      [hook] = RoomAlerts.list_hooks(scope)
      assert render(element(view, "#new-hook-url")) =~ "/hooks/alerts/#{hook.id}"

      view |> element("#hook-#{hook.id} button", "Remove") |> render_click()
      assert RoomAlerts.list_hooks(scope) == []
    end

    test "marks a broken room alert endpoint and a private webhook whose creator left",
         %{conn: conn, scope: scope, owner: owner} do
      sam = member_fixture(%{"name" => "Sam"})
      room = room_fixture(owner, %{"name" => "ops", "kind" => "private"})
      {:ok, _} = Techat.Chat.add_member(scope, room.id, sam.id)

      {:ok, hook, _} =
        RoomAlerts.add_hook(scope, %{"name" => "onq alerts", "room_id" => "#{room.id}"})

      {:ok, webhook, _} =
        Webhooks.add_webhook(scope, %{
          "name" => "private-hook",
          "url" => "http://127.0.0.1:9/in",
          "room_id" => room.id,
          "allow_private" => true,
          "events" => ["message.created"]
        })

      # Owner leaves the private room.
      {:ok, _} = Techat.Chat.leave_room(scope, room.id)

      {:ok, view, _} = live(conn, ~p"/admin")
      assert has_element?(view, "#hook-#{hook.id}", "Broken")
      assert has_element?(view, "#hook-#{hook.id}", "no longer in the room")
      assert has_element?(view, "#webhook-#{webhook.id}", "Skipped")
      assert has_element?(view, "#webhook-#{webhook.id}", "no longer read this private room")
    end

    test "shows Deliveries disclosure live, sends test event with busy state, refuses while paused, and retries failed deliveries",
         %{conn: conn, scope: scope} do
      service = Techat.FakePush.start()
      {:ok, general} = Techat.Chat.get_room(scope, "general")

      {:ok, webhook, _secret} =
        Webhooks.add_webhook(scope, %{
          "name" => "onq",
          "url" => service.url <> "/in",
          "allow_private" => true,
          "events" => ["message.created"]
        })

      {:ok, view, _} = live(conn, ~p"/admin")

      # Add form has message.updated and message.deleted unchecked with their sentences.
      view |> element("#add-webhook-toggle") |> render_click()
      refute has_element?(view, "#webhook-event-message\\.updated[checked]")
      refute has_element?(view, "#webhook-event-message\\.deleted[checked]")
      assert has_element?(view, "#webhook-event-message\\.updated-means", "A message is edited.")
      assert has_element?(view, "#webhook-event-message\\.deleted-means", "A message is removed.")

      # Deliveries disclosure starts closed, opens to show empty state.
      assert has_element?(view, "#deliveries-toggle-#{webhook.id}[aria-expanded=false]")
      refute has_element?(view, "#webhook-deliveries-#{webhook.id}")
      view |> element("#deliveries-toggle-#{webhook.id}") |> render_click()
      assert has_element?(view, "#deliveries-toggle-#{webhook.id}[aria-expanded=true]")
      assert has_element?(view, "#webhook-deliveries-#{webhook.id}", "No deliveries yet.")

      # Send test event: button goes busy while in flight, then lands in Deliveries.
      html = view |> element("#send-test-webhook-#{webhook.id}") |> render_click()
      assert html =~ "Sending…"
      assert html =~ ~r/id="send-test-webhook-#{webhook.id}"[^>]*disabled/
      assert render_async(view) =~ "webhook.test"
      assert_receive {:push_request, _}
      refute has_element?(view, "#send-test-webhook-#{webhook.id}[disabled]")
      assert has_element?(view, "#webhook-deliveries-#{webhook.id}", "webhook.test")
      assert has_element?(view, "#webhook-deliveries-#{webhook.id}", "201")
      assert has_element?(view, "#webhook-deliveries-#{webhook.id}", "1 try")

      # Live update when a failed delivery lands, with Retry button.
      Techat.FakePush.respond(service, 500)
      {:ok, _} = Techat.Chat.create_message(scope, general, %{"body" => "Boom"})
      for _ <- 1..3, do: assert_receive({:push_request, _})
      send(view.pid, :flush_webhooks_reload)

      assert has_element?(view, "#webhook-deliveries-#{webhook.id}", "message.created")
      assert has_element?(view, "#webhook-deliveries-#{webhook.id}", "answered 500")
      assert has_element?(view, "#webhook-deliveries-#{webhook.id}", "3 tries")

      [%{deliveries: [failed | _]}] = Webhooks.list_webhooks(scope)
      assert has_element?(view, "#retry-delivery-#{failed.id}", "Retry")

      # Retry succeeds with same event_id and updates the row live.
      Techat.FakePush.respond(service, 200)
      view |> element("#retry-delivery-#{failed.id}") |> render_click()
      assert_receive {:push_request, retry_req}
      assert retry_req.headers["webhook-id"] == failed.event_id
      assert has_element?(view, "#webhook-delivery-#{failed.id}", "200")
      assert has_element?(view, "#webhook-delivery-#{failed.id}", "4 tries")
      refute has_element?(view, "#retry-delivery-#{failed.id}")

      # A failed delivery whose message is then removed shows "Its message was removed." with no Retry.
      Techat.FakePush.respond(service, 500)
      {:ok, doomed} = Techat.Chat.create_message(scope, general, %{"body" => "Doomed"})
      for _ <- 1..3, do: assert_receive({:push_request, _})
      send(view.pid, :flush_webhooks_reload)
      [%{deliveries: [doomed_delivery | _]}] = Webhooks.list_webhooks(scope)
      assert has_element?(view, "#retry-delivery-#{doomed_delivery.id}", "Retry")

      {:ok, _} = Techat.Chat.delete_message(scope, doomed.id)
      {:ok, view, _} = live(conn, ~p"/admin")
      view |> element("#deliveries-toggle-#{webhook.id}") |> render_click()

      assert has_element?(
               view,
               "#webhook-delivery-#{doomed_delivery.id}",
               "Its message was removed."
             )

      refute has_element?(view, "#retry-delivery-#{doomed_delivery.id}")

      # Hand-sent retry on a delivery whose message was removed flashes a clear sentence.
      html = render_hook(view, "retry_delivery", %{"id" => "#{doomed_delivery.id}"})
      assert html =~ "Its message was removed."

      # Burst of :webhooks_changed messages coalesces reloads instead of reloading once per message.
      counter = :counters.new(1, [])
      handler_id = "admin-live-coalesce-#{System.unique_integer()}"

      :telemetry.attach(
        handler_id,
        [:techat, :repo, :query],
        fn _event, _meas, _meta, _cfg -> :counters.add(counter, 1, 1) end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      for _ <- 1..10, do: send(view.pid, :webhooks_changed)
      _ = render(view)
      assert :counters.get(counter, 1) <= 10

      # Paused refusal on Send test event.
      Instance.pause_outbound("manual")
      html = view |> element("#send-test-webhook-#{webhook.id}") |> render_click()
      assert html =~ "Outbound webhooks are paused."
      refute_receive {:push_request, _}, 50

      # Hand-sent malformed events never crash.
      render_hook(view, "toggle_deliveries", %{"id" => "bad"})
      render_hook(view, "test_webhook", %{"id" => "bad"})
      render_hook(view, "retry_delivery", %{"id" => "bad"})
      assert Process.alive?(view.pid)
    end

    test "a hand-sent LiveView event from someone who lost owner role is refused",
         %{conn: conn, scope: scope, owner: owner} do
      service = Techat.FakePush.start()
      _other_owner = owner_fixture(%{"name" => "Other"})

      {:ok, webhook, _} =
        Webhooks.add_webhook(scope, %{
          "name" => "onq",
          "url" => service.url <> "/in",
          "allow_private" => true,
          "events" => ["message.created"]
        })

      {:ok, view, _} = live(conn, ~p"/admin")

      # Demote the signed-in owner to a regular member in the database.
      Techat.Repo.update_all(
        from(m in Techat.Accounts.Member, where: m.id == ^owner.id),
        set: [role: "member"]
      )

      assert {:error, {:redirect, _}} =
               render_hook(view, "test_webhook", %{"id" => "#{webhook.id}"})

      refute_receive {:push_request, _}, 50
    end
  end
end
