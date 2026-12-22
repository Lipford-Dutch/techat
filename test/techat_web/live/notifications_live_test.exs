defmodule TechatWeb.NotificationsLiveTest do
  @moduledoc """
  The Notifications page, the browser's part played through its hook's
  events, and the rule that nobody is sent a push about the room or thread
  they have open in a focused window.
  """
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Techat.{Chat, FakePush, Push, Repo}
  alias Techat.Accounts.Scope
  alias Techat.Push.{Subscription, Throttle}

  defp scope(member), do: Scope.for_member(member)

  setup %{conn: conn} do
    previous = Application.get_env(:techat, Techat.Push)

    Application.put_env(:techat, Techat.Push,
      enabled: true,
      allow_loopback: true,
      report_to: self()
    )

    on_exit(fn -> Application.put_env(:techat, Techat.Push, previous) end)
    Throttle.reset()
    Techat.Push.Holds.reset()

    _owner = owner_fixture(%{"name" => "Olive"})
    sam = member_fixture(%{"name" => "Sam"})
    lee = member_fixture(%{"name" => "Lee"})

    %{
      sam: sam,
      lee: lee,
      push: FakePush.start(),
      sam_conn: sign_in_member(conn, sam),
      lee_conn: sign_in_member(Phoenix.ConnTest.build_conn(), lee)
    }
  end

  # Waits for what an event came to. A target queued for sending is waited
  # for too and reads `{:sent, statuses}`, one per device.
  defp done do
    assert_receive {:push_done, outcome}, 5_000

    Enum.map(outcome, fn
      {id, kind, {:queued, conversation}} ->
        assert_receive {:push_sent, ^id, ^conversation, statuses}, 5_000
        {id, kind, {:sent, statuses}}

      other ->
        other
    end)
  end

  defp device_hook(view), do: element(view, "#this-device")

  test "signed out, the page sends you to sign in" do
    assert {:error, {:redirect, %{to: "/sign-in"}}} =
             live(Phoenix.ConnTest.build_conn(), ~p"/settings/notifications")
  end

  test "the page is no-store and in the sidebar", %{sam_conn: conn} do
    conn = get(conn, ~p"/settings/notifications")
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    html = html_response(conn, 200)
    assert html =~ ~s(id="notifications-link")
    assert html =~ "Checking what this browser can do"
    assert html =~ ~s(data-key="#{Push.public_key()}")
  end

  test "each browser state says what to do", %{sam_conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/settings/notifications")

    for {state, words} <- [
          {"ios_install", "add techat to your Home Screen first"},
          {"denied", "Notifications are blocked for techat in this browser"},
          {"insecure", "need techat to be opened over HTTPS"},
          {"unsupported", "cannot show notifications from a website"},
          {"desktop", "The desktop app shows notifications itself while it is open"},
          {"off", "Notifications are off on this device"}
        ] do
      html = render_hook(device_hook(view), "device_state", %{"state" => state})
      assert html =~ words
    end

    assert has_element?(view, "#turn-on", "Turn on notifications for this device")

    # A state the page does not know reads as unsupported.
    assert render_hook(device_hook(view), "device_state", %{"state" => %{"x" => 1}}) =~
             "cannot show notifications"
  end

  test "turning on saves this device, which can be tested, renamed and removed",
       %{sam_conn: conn, sam: sam, push: push} do
    {:ok, view, _html} = live(conn, ~p"/settings/notifications")
    browser = FakePush.browser()
    endpoint = push.url <> "/push/sam-phone"

    render_hook(
      device_hook(view),
      "subscribe",
      FakePush.subscription_params(browser, endpoint, "Firefox on Android")
    )

    assert_reply(view, %{ok: true})

    html =
      render_hook(device_hook(view), "device_state", %{
        "state" => "subscribed",
        "endpoint" => endpoint
      })

    assert html =~ "Notifications are on for this device (Firefox on Android)."
    [device] = Push.list_devices(scope(sam))
    assert has_element?(view, "#device-#{device.id}", "This device")

    view |> element("#send-test") |> render_click()
    assert render(view) =~ "A test notification is on its way"
    assert [{_, :test, {:sent, [201]}}] = done()
    assert_receive {:push_request, request}
    assert FakePush.open(request, browser)["title"] == "techat"

    view |> element("#device-#{device.id} button", "Rename") |> render_click()

    view
    |> form("#rename-#{device.id}", device: %{name: "Work phone"})
    |> render_submit()

    assert has_element?(view, "#device-#{device.id}", "Work phone")

    view |> element("#device-#{device.id} button", "Remove") |> render_click()
    assert_push_event(view, "push:unsubscribe", %{})
    assert Push.list_devices(scope(sam)) == []
    assert has_element?(view, "#no-devices")
  end

  test "a subscription made with keys replaced since the page loaded says to reload",
       %{sam_conn: conn, push: push} do
    {:ok, view, _html} = live(conn, ~p"/settings/notifications")
    params = FakePush.subscription_params(FakePush.browser(), push.url <> "/push/stale")
    {other, _} = :crypto.generate_key(:ecdh, :prime256v1)

    render_hook(device_hook(view), "subscribe", %{
      params
      | "key" => Base.url_encode64(other, padding: false)
    })

    assert_reply(view, %{ok: false})
    assert has_element?(view, "#device-error", "Reload the page and turn notifications on again.")
  end

  test "an endpoint that is another person's device, with other keys, says so and keeps it",
       %{sam_conn: conn, lee: lee, push: push} do
    {device, _} = FakePush.subscribe(push, lee)
    {:ok, view, _html} = live(conn, ~p"/settings/notifications")
    params = FakePush.subscription_params(FakePush.browser(), device.endpoint)

    render_hook(device_hook(view), "subscribe", params)
    assert_reply(view, %{ok: false})
    assert has_element?(view, "#device-error", "Another person's device already uses")
    assert Repo.get!(Techat.Push.Subscription, device.id).member_id == lee.id
  end

  test "a refused subscription says why and replies not ok", %{sam_conn: conn, push: push} do
    {:ok, view, _html} = live(conn, ~p"/settings/notifications")

    render_hook(device_hook(view), "subscribe", %{"endpoint" => push.url, "keys" => "nope"})
    assert_reply(view, %{ok: false})
    assert has_element?(view, "#device-error", "push service is not one techat can reach")
  end

  test "the eleventh device is refused, also when two arrive at once",
       %{sam_conn: conn, sam: sam, push: push} do
    for _ <- 1..9, do: FakePush.subscribe(push, sam)
    {:ok, one, _} = live(conn, ~p"/settings/notifications")
    {:ok, two, _} = live(conn, ~p"/settings/notifications")

    [first, second] =
      for {view, n} <- [{one, 1}, {two, 2}] do
        params =
          FakePush.subscription_params(FakePush.browser(), push.url <> "/push/at-once-#{n}")

        Task.async(fn -> render_hook(device_hook(view), "subscribe", params) end)
      end

    Task.await_many([first, second], 10_000)
    assert length(Push.list_devices(scope(sam))) == 10
    errors = for view <- [one, two], has_element?(view, "#device-error"), do: render(view)
    assert [error] = errors
    assert error =~ "You have 10 devices with notifications on"
  end

  test "nobody can see, rename, remove or test another person's device by a hand-sent event",
       %{lee_conn: conn, sam: sam, push: push} do
    {device, _} = FakePush.subscribe(push, sam)
    {:ok, view, html} = live(conn, ~p"/settings/notifications")
    refute html =~ device.name
    id = Integer.to_string(device.id)

    render_hook(view, "start_rename", %{"id" => id})
    refute has_element?(view, "#rename-#{id}")
    render_hook(view, "rename_device", %{"device_id" => id, "device" => %{"name" => "Mine now"}})
    render_hook(view, "remove_device", %{"id" => id})
    render_hook(view, "send_test", %{"id" => id})
    render_hook(view, "turn_off", %{"endpoint" => device.endpoint})

    assert render(view) =~ "That device is not one of yours."
    assert Repo.get!(Subscription, device.id).name == "Test phone"
    refute_receive {:push_done, _}, 200
  end

  test "malformed events do not crash the page", %{sam_conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/settings/notifications")

    for {event, params} <- [
          {"subscribe", %{"endpoint" => ["a"], "keys" => %{"p256dh" => 1}}},
          {"subscribe", %{}},
          {"device_state", %{"state" => ["subscribed"], "endpoint" => %{}}},
          {"rename_device", %{"device_id" => "99999999999999999999999", "device" => "x"}},
          {"remove_device", %{"id" => %{"a" => 1}}},
          {"send_test", %{"id" => "1e3"}},
          {"start_rename", %{}},
          {"save_settings", %{"settings" => ["x"]}},
          {"turn_off", %{"endpoint" => 5}},
          {"turn_off", %{}},
          {"remove_device", %{}},
          {"remove_device", %{"id" => "99999999999999999999999"}},
          {"remove_device", %{"id" => "9223372036854775808"}},
          {"send_test", %{}},
          {"send_test", %{"id" => "99999999999999999999999"}},
          {"start_rename", %{"id" => "-1"}},
          {"start_rename", %{"id" => "0042"}},
          {"rename_device", %{}},
          {"rename_device", %{"device_id" => "1", "device" => %{"name" => ["x"]}}},
          {"device_state", %{}},
          {"save_settings", %{}},
          {"save_settings", %{"settings" => %{"mentions" => %{"a" => 1}}}},
          {"subscribe", %{"endpoint" => "https://push.example.com/x"}},
          {"subscribe", ["not", "a", "map"]},
          {"nonsense", %{}}
        ] do
      render_hook(view, event, params)
    end

    assert render(view) =~ "Notifications"
  end

  test "the four kinds and show text are saved", %{sam_conn: conn, sam: sam} do
    {:ok, view, _html} = live(conn, ~p"/settings/notifications")

    for label <- [
          "Mentions",
          "Direct messages",
          "Questions",
          "Work requests",
          "Show message text"
        ] do
      assert has_element?(view, "#settings-form label span.text-body", label)
    end

    assert has_element?(
             view,
             "#settings-form label span.text-meta.text-ink-muted",
             "Someone mentions you with @."
           )

    view
    |> form("#settings-form",
      settings: %{
        mentions: "false",
        direct_messages: "true",
        questions: "false",
        work: "true",
        show_text: "false"
      }
    )
    |> render_submit()

    assert render(view) =~ "Your choices are saved."
    settings = Push.settings(scope(sam))
    refute settings.mentions or settings.questions or settings.show_text
    assert settings.direct_messages and settings.work
  end

  describe "someone looking at the room" do
    test "gets no push while the room is open in a focused window; does once it is not",
         %{lee_conn: conn, sam: sam, lee: lee, push: push} do
      FakePush.subscribe(push, lee)
      {:ok, general} = Chat.get_room(scope(sam), "general")
      {:ok, view, _html} = live(conn, ~p"/rooms/general")

      {:ok, _} = Chat.create_message(scope(sam), general, %{"body" => "@Lee look"})
      assert [{_, :mentions, :viewing}] = done()

      render_hook(view, "window_focus", %{"focused" => false})
      {:ok, _} = Chat.create_message(scope(sam), general, %{"body" => "@Lee look now"})
      assert [{_, :mentions, {:sent, [201]}}] = done()
    end

    test "a reply only in a thread is pushed unless that thread is open",
         %{lee_conn: conn, sam: sam, lee: lee, push: push} do
      FakePush.subscribe(push, lee)
      {:ok, general} = Chat.get_room(scope(sam), "general")
      {:ok, parent} = Chat.create_message(scope(sam), general, %{"body" => "Plan"})
      done()
      {:ok, view, _html} = live(conn, ~p"/rooms/general")

      reply = fn body ->
        {:ok, _} =
          Chat.create_message(scope(sam), general, %{"body" => body, "parent_id" => parent.id})
      end

      reply.("@Lee in the thread")
      assert [{_, :mentions, {:sent, [201]}}] = done()

      Throttle.reset()
      view |> element("#reply-in-thread-#{parent.id}") |> render_click()
      reply.("@Lee again")
      assert [{_, :mentions, :viewing}] = done()
    end
  end
end
