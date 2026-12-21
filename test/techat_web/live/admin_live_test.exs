defmodule TechatWeb.AdminLiveTest do
  use TechatWeb.ConnCase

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
  end
end
