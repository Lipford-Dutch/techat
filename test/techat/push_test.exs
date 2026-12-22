defmodule Techat.PushTest do
  use Techat.DataCase

  import ExUnit.CaptureLog
  import Techat.WorkFixtures

  alias Techat.{Chat, FakePush, Push, Questions, Work}
  alias Techat.Accounts.{Admin, Scope}
  alias Techat.Push.{Encryption, Endpoint, Keys, Payload, Subscription, Throttle}

  defp scope(member), do: Scope.for_member(member)

  setup do
    previous = Application.get_env(:techat, Techat.Push)
    put_push_config([])
    on_exit(fn -> Application.put_env(:techat, Techat.Push, previous) end)
    Throttle.reset()
    Techat.Push.Holds.reset()

    owner = owner_fixture(%{name: "Olive"})
    sam = member_fixture(%{name: "Sam"})
    lee = member_fixture(%{name: "Lee"})
    {:ok, general} = Chat.get_room(scope(sam), "general")
    %{owner: owner, sam: sam, lee: lee, general: general, push: FakePush.start()}
  end

  defp put_push_config(extra) do
    Application.put_env(
      :techat,
      Techat.Push,
      Keyword.merge([enabled: true, allow_loopback: true, report_to: self()], extra)
    )
  end

  # Waits for the task an event started and answers its outcome.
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

  defp post(member, room, body) do
    {:ok, message} = Chat.create_message(scope(member), room, %{"body" => body})
    message
  end

  describe "a push as sent" do
    test "is signed with the install's key, carries TTL and aes128gcm, and decrypts to the payload",
         %{sam: sam, lee: lee, general: general, push: push} do
      {_device, browser} = FakePush.subscribe(push, lee)
      message = post(sam, general, "Can you look at **the build**, @Lee?")

      assert [{_, :mentions, {:sent, [201]}}] = done()
      assert_receive {:push_request, request}

      assert request.headers["ttl"] == "86400"
      assert request.headers["content-encoding"] == "aes128gcm"
      assert request.headers["content-type"] == "application/octet-stream"

      # Authorization: vapid t=<JWT>, k=<public key>; the JWT verifies with it.
      "vapid t=" <> rest = request.headers["authorization"]
      [jwt, "k=" <> key] = String.split(rest, ", ")
      assert key == Push.public_key()
      {:ok, public} = Base.url_decode64(key, padding: false)
      [header, claims, signature] = String.split(jwt, ".")

      {:ok, <<r::unsigned-big-256, s::unsigned-big-256>>} =
        Base.url_decode64(signature, padding: false)

      der = :public_key.der_encode(:"ECDSA-Sig-Value", {:"ECDSA-Sig-Value", r, s})
      assert :crypto.verify(:ecdsa, :sha256, header <> "." <> claims, der, [public, :prime256v1])

      assert %{"alg" => "ES256", "typ" => "JWT"} = decode_part(header)
      claims = decode_part(claims)
      assert claims["aud"] == push.url
      assert claims["exp"] > System.system_time(:second)
      assert claims["sub"] =~ ~r/^(https:|mailto:)/

      payload = FakePush.open(request, browser)

      assert payload == %{
               "title" => "Sam in #general",
               "body" => "Can you look at the build, @Lee?",
               "url" => "/rooms/general?at=#{message.id}",
               "tag" => "room-#{general.id}",
               "icon" => "/images/icon-192.png",
               # Lee's unread total, for the installed app's badge.
               "unread" => 1
             }

      assert byte_size(Jason.encode!(payload)) < 3_000
    end

    test "a payload never passes 3,000 bytes, and its text is cut to 120 characters" do
      room = %Techat.Chat.Room{kind: "open", name: String.duplicate("名", 80), slug: "x"}

      target = %{
        kind: :mentions,
        room: room,
        title: String.duplicate("e\u0301", 300),
        text: String.duplicate("a\u0301\u0302\u0303 ", 5_000),
        suffix: nil,
        url: "/rooms/x",
        tag: "room-1"
      }

      json = Payload.build(target, 1, true)
      assert byte_size(json) < 3_000
      %{"title" => title, "body" => body} = Jason.decode!(json)
      assert String.length(body) <= 120 and String.ends_with?(body, "…")
      assert String.length(title) <= 120
    end

    test "the text loses direction overrides, zero-width characters and control characters" do
      room = %Techat.Chat.Room{kind: "open", name: "general", slug: "general"}
      # A family emoji needs its zero-width joiners.
      family = "\u{1F468}\u200D\u{1F469}\u200D\u{1F467}"

      target = %{
        kind: :mentions,
        room: room,
        title: "Sam\u202E\u2066 in #general\u200F\u061C",
        text: "pay\u200B\u200C\uFEFF\u202Dnow\u2069\u200E\u0007\e[31mred #{family}",
        suffix: nil,
        url: "/rooms/general",
        tag: "room-1"
      }

      %{"title" => title, "body" => body} = Jason.decode!(Payload.build(target, 1, true))
      assert title == "Sam in #general"
      assert body == "paynow [31mred #{family}"
      refute body =~ ~r/[\x{202A}-\x{202E}\x{2066}-\x{2069}\x{200B}\x{200C}\x{FEFF}]/u
    end

    test "the address is always a path on this install" do
      assert Payload.path!("/rooms/general?at=4") == "/rooms/general?at=4"

      for bad <- [
            "https://evil.example/",
            "//evil.example/x",
            "/\\evil.example",
            "javascript:x",
            "",
            nil,
            "/a b",
            "/a\nb"
          ] do
        assert Payload.path!(bad) == "/"
      end
    end
  end

  defp decode_part(part), do: part |> Base.url_decode64!(padding: false) |> Jason.decode!()

  describe "who is sent what" do
    test "never the author, never a deactivated member", %{
      owner: owner,
      sam: sam,
      lee: lee,
      push: push
    } do
      FakePush.subscribe(push, sam)
      FakePush.subscribe(push, lee)
      {:ok, dm} = Chat.start_direct(scope(sam), [lee.id])

      post(sam, dm, "Lunch?")
      assert [{lee_id, :direct_messages, {:sent, [201]}}] = done()
      assert lee_id == lee.id
      assert_receive {:push_request, _}

      {:ok, _} = Admin.deactivate_member(scope(owner), lee.id)
      post(sam, dm, "Still there?")
      assert [{_, :direct_messages, :inactive}] = done()
      refute_received {:push_request, _}
    end

    test "not for a room the member can no longer read when it is sent",
         %{sam: sam, lee: lee, push: push} do
      FakePush.subscribe(push, lee)
      plans = room_fixture(sam, %{name: "Plans", kind: "private"})
      {:ok, _} = Chat.add_member(scope(sam), plans.id, lee.id)

      put_push_config(enabled: false)
      message = post(sam, plans, "@Lee the numbers")
      assert message.mention_ids == [lee.id]
      {:ok, _} = Chat.leave_room(scope(lee), plans.id)

      put_push_config([])
      Push.message_created(plans, message)
      assert [{_, :mentions, :no_access}] = done()
      refute_received {:push_request, _}
    end

    test "each kind reaches the right person and obeys its switch",
         %{sam: sam, lee: lee, general: general, push: push} do
      {_, lee_browser} = FakePush.subscribe(push, lee)
      {_, sam_browser} = FakePush.subscribe(push, sam)
      {agent, _token} = agent_fixture(sam, %{name: "Claude", rooms: [general]})

      # A mention.
      post(sam, general, "@Lee hello")
      assert [{_, :mentions, {:sent, _}}] = done()
      assert_receive {:push_request, request}
      assert FakePush.open(request, lee_browser)["title"] == "Sam in #general"

      # A direct message.
      {:ok, dm} = Chat.start_direct(scope(sam), [lee.id])
      message = post(sam, dm, "In private")
      assert [{_, :direct_messages, {:sent, _}}] = done()
      assert_receive {:push_request, request}
      payload = FakePush.open(request, lee_browser)
      assert payload["title"] == "Sam in a direct message"
      assert payload["body"] == "In private"
      assert payload["url"] == "/rooms/#{dm.slug}?at=#{message.id}"

      # A question waiting on the agent's owner.
      {:ok, question} = Questions.ask(scope(agent), general, %{"body" => "Ship it?"})
      assert [{sam_id, :questions, {:sent, _}}] = done()
      assert sam_id == sam.id
      assert_receive {:push_request, request}
      payload = FakePush.open(request, sam_browser)
      assert payload["title"] == "Claude · Sam is waiting on you"
      assert payload["url"] == "/rooms/general/threads/#{question.message_id}"

      # Work Lee asked for finished: Lee hears; Sam, the owner, does not.
      {:ok, _} = Work.allow_starter(scope(sam), agent.id, lee.id)
      request = request_fixture(lee, general, agent, "Fix the build")
      assert done() == []
      {connector, _} = connector_fixture(sam)
      {:ok, _r, claim} = Work.take(connector, 0)
      {:ok, _} = Work.report_started(connector, request.id, claim)
      {:ok, _} = Work.report_finished(connector, request.id, claim, 0)
      assert [{lee_id, :work, {:sent, _}}] = done()
      assert lee_id == lee.id
      assert_receive {:push_request, pushed}
      payload = FakePush.open(pushed, lee_browser)
      assert payload["title"] == "Work request for Claude · Sam: finished"
      assert payload["body"] == "Fix the build"
      assert payload["url"] == "/rooms/general/threads/#{request.thread_id}"

      # Work that failed: whoever asked and the owner.
      request = request_fixture(lee, general, agent, "Try again")
      assert done() == []
      {:ok, _r, claim} = Work.take(connector, 0)
      {:ok, _} = Work.report_started(connector, request.id, claim)
      {:ok, _} = Work.report_finished(connector, request.id, claim, 2)
      outcome = done()

      assert Enum.sort(for {id, :work, {:sent, _}} <- outcome, do: id) ==
               Enum.sort([lee.id, sam.id])

      assert_receive {:push_request, _}
      assert_receive {:push_request, _}

      # Each switch turns its kind off.
      for kind <- ["mentions", "direct_messages"] do
        {:ok, _} = Push.update_settings(scope(lee), %{kind => "false"})
      end

      post(sam, general, "@Lee again")
      assert [{_, :mentions, :switched_off}] = done()
      post(sam, dm, "again")
      assert [{_, :direct_messages, :switched_off}] = done()

      {:ok, _} = Push.update_settings(scope(sam), %{"questions" => "false", "work" => "false"})
      {:ok, _} = Questions.ask(scope(agent), general, %{"body" => "And this?"})
      assert [{_, :questions, :switched_off}] = done()
      refute_received {:push_request, _}
    end

    test "ten messages in one conversation within seconds make one push",
         %{sam: sam, lee: lee, general: general, push: push} do
      FakePush.subscribe(push, lee)

      for n <- 1..10, do: post(sam, general, "@Lee number #{n}")
      outcomes = for _ <- 1..10, do: done()
      results = for [{_, :mentions, result}] <- outcomes, do: result

      assert Enum.count(results, &match?({:sent, _}, &1)) == 1
      assert Enum.count(results, &(&1 == :held)) == 9
      assert_receive {:push_request, _}
      refute_receive {:push_request, _}, 200
    end

    test "the next push after the window says how many it stands for" do
      t0 = 1_000_000
      assert Throttle.take(7, {:room, 1}, t0) == {:send, 1}
      assert Throttle.take(7, {:room, 1}, t0 + 1_000) == :hold
      assert Throttle.take(7, {:room, 2}, t0 + 1_000) == {:send, 1}
      assert Throttle.take(8, {:room, 1}, t0 + 1_000) == {:send, 1}
      assert Throttle.take(7, {:room, 1}, t0 + 29_000) == :hold
      assert Throttle.take(7, {:room, 1}, t0 + 30_000) == {:send, 3}

      target = %{
        kind: :mentions,
        room: %Techat.Chat.Room{kind: "open"},
        title: "Sam in #general",
        text: "hello",
        suffix: nil,
        url: "/",
        tag: "room-1"
      }

      assert Jason.decode!(Payload.build(target, 3, true))["body"] ==
               "3 new messages. Latest: hello"
    end

    test "a private room's or direct message's text is left out when show text is off",
         %{sam: sam, lee: lee, general: general, push: push} do
      {_, browser} = FakePush.subscribe(push, lee)
      {:ok, _} = Push.update_settings(scope(lee), %{"show_text" => "false"})
      plans = room_fixture(sam, %{name: "Plans", kind: "private"})
      {:ok, _} = Chat.add_member(scope(sam), plans.id, lee.id)
      {:ok, dm} = Chat.start_direct(scope(sam), [lee.id])

      post(sam, plans, "@Lee the secret plan")
      post(sam, dm, "the secret note")
      post(sam, general, "@Lee the open news")

      payloads =
        for _ <- 1..3 do
          done()
          assert_receive {:push_request, request}
          FakePush.open(request, browser)
        end

      json = Jason.encode!(payloads)
      refute json =~ "secret"
      assert json =~ "the open news"
      assert Enum.any?(payloads, &(&1 == Map.put(&1, "title", "Sam in #Plans")))
      assert Enum.any?(payloads, &(&1["body"] == "New direct message"))
    end
  end

  describe "work that ends" do
    setup %{sam: sam, lee: lee, general: general, push: push} do
      {agent, _token} = agent_fixture(sam, %{name: "Claude", rooms: [general]})
      {:ok, _} = Work.allow_starter(scope(sam), agent.id, lee.id)
      {connector, _} = connector_fixture(sam)
      {_, lee_browser} = FakePush.subscribe(push, lee)
      {_, sam_browser} = FakePush.subscribe(push, sam)
      %{agent: agent, connector: connector, lee_browser: lee_browser, sam_browser: sam_browser}
    end

    # A request Lee asks for, taken by Sam's connector: `{request, claim}`.
    defp asked_and_taken(lee, general, agent, connector, text) do
      request = request_fixture(lee, general, agent, text)
      assert done() == []
      {:ok, _r, claim} = Work.take(connector, 0)
      {request, claim}
    end

    # Exactly one task ran for the end, with these people and nothing more.
    defp ended_once(expected_ids) do
      outcome = done()

      assert Enum.sort(for {id, :work, {:sent, [201]}} <- outcome, do: id) ==
               Enum.sort(expected_ids)

      for _ <- expected_ids, do: assert_receive({:push_request, _})
      refute_receive {:push_done, _}, 200
      refute_received {:push_request, _}
    end

    test "finished: once, to whoever asked, opening the request's thread",
         %{lee: lee, general: general, agent: agent, connector: connector, lee_browser: browser} do
      {request, claim} = asked_and_taken(lee, general, agent, connector, "Build it")
      {:ok, _} = Work.report_started(connector, request.id, claim)
      {:ok, _} = Work.report_finished(connector, request.id, claim, 0)
      outcome = done()
      assert [{lee_id, :work, {:sent, [201]}}] = outcome
      assert lee_id == lee.id
      assert_receive {:push_request, pushed}

      assert FakePush.open(pushed, browser)["url"] ==
               "/rooms/general/threads/#{request.thread_id}"

      # A repeated report changes nothing and sends nothing.
      assert {:conflict, _, _} = Work.report_finished(connector, request.id, claim, 0)
      refute_receive {:push_done, _}, 200
    end

    test "failed with an exit status: whoever asked and the owner",
         %{sam: sam, lee: lee, general: general, agent: agent, connector: connector} do
      {request, claim} = asked_and_taken(lee, general, agent, connector, "Build it")
      {:ok, _} = Work.report_started(connector, request.id, claim)
      {:ok, _} = Work.report_finished(connector, request.id, claim, 2)
      ended_once([lee.id, sam.id])
    end

    test "declined by the connector: whoever asked and the owner, with the reason",
         %{sam: sam, lee: lee, general: general, agent: agent, connector: connector} do
      {request, claim} = asked_and_taken(lee, general, agent, connector, "Build it")
      {:ok, _} = Work.report_declined(connector, request.id, claim, "no_mapping")
      outcome = done()

      assert Enum.sort(for {id, :work, {:sent, _}} <- outcome, do: id) ==
               Enum.sort([lee.id, sam.id])

      assert_receive {:push_request, _}
      assert_receive {:push_request, _}
      refute_receive {:push_done, _}, 200
    end

    test "failed by the time limit: once, from the sweep",
         %{sam: sam, lee: lee, general: general, agent: agent, connector: connector} do
      {request, claim} = asked_and_taken(lee, general, agent, connector, "Build it")
      {:ok, _} = Work.report_started(connector, request.id, claim)
      later = DateTime.add(DateTime.utc_now(:second), 13, :hour)
      Work.sweep(later)
      ended_once([lee.id, sam.id])
      Work.sweep(DateTime.add(later, 1, :hour))
      refute_receive {:push_done, _}, 200
    end

    test "asked from a thread reply: opens that thread",
         %{lee: lee, general: general, agent: agent, connector: connector, lee_browser: browser} do
      parent = post(lee, general, "The plan")
      assert done() == []

      {:ok, reply} =
        Chat.create_message(scope(lee), general, %{
          "body" => "Do step 1",
          "parent_id" => parent.id
        })

      assert done() == []
      {:ok, request} = Work.ask_to_start(scope(lee), reply.id, agent.id)
      assert request.thread_id == parent.id
      {:ok, _r, claim} = Work.take(connector, 0)
      {:ok, _} = Work.report_started(connector, request.id, claim)
      {:ok, _} = Work.report_finished(connector, request.id, claim, 0)
      assert [{_, :work, {:sent, [201]}}] = done()
      assert_receive {:push_request, pushed}
      assert FakePush.open(pushed, browser)["url"] == "/rooms/general/threads/#{parent.id}"
    end

    test "in a muted room: whoever asked still hears, the owner who did not ask does not",
         %{sam: sam, lee: lee, general: general, agent: agent, connector: connector} do
      {:ok, _} = Chat.set_notification_level(scope(lee), general, "muted")
      {:ok, _} = Chat.set_notification_level(scope(sam), general, "muted")
      {request, claim} = asked_and_taken(lee, general, agent, connector, "Build it")
      {:ok, _} = Work.report_started(connector, request.id, claim)
      {:ok, _} = Work.report_finished(connector, request.id, claim, 2)
      outcome = done()
      lee_id = lee.id
      sam_id = sam.id
      assert {^lee_id, :work, {:sent, [201]}} = List.keyfind(outcome, lee_id, 0)
      assert {^sam_id, :work, :switched_off} = List.keyfind(outcome, sam_id, 0)
    end

    test "cancelled, by a person or because access was lost: nothing is sent",
         %{sam: sam, lee: lee, general: general, agent: agent, connector: connector} do
      request = request_fixture(lee, general, agent, "One")
      assert done() == []
      {:ok, _} = Work.cancel(scope(lee), request.id)

      {request, _claim} = asked_and_taken(lee, general, agent, connector, "Two")
      :ok = Work.remove_starter(scope(sam), agent.id, lee.id)
      assert Repo.get!(Work.Request, request.id).status == "cancelled"
      refute_receive {:push_done, _}, 300
      refute_received {:push_request, _}
    end
  end

  describe "what the push service answers" do
    test "404 and 410 remove the device", %{sam: sam, lee: lee, general: general, push: push} do
      for status <- [404, 410] do
        Throttle.reset()
        {device, _} = FakePush.subscribe(push, lee)
        FakePush.respond(push, status)
        post(sam, general, "@Lee hi")
        assert [{_, :mentions, {:sent, [^status]}}] = done()
        refute Repo.get(Subscription, device.id)
      end
    end

    test "a 500 counts, and removes the device only after a week of failures",
         %{sam: sam, lee: lee, general: general, push: push} do
      {device, _} = FakePush.subscribe(push, lee)
      FakePush.respond(push, 500)
      post(sam, general, "@Lee hi")
      assert [{_, :mentions, {:sent, [500]}}] = done()
      device = Repo.get!(Subscription, device.id)
      assert device.failures == 1
      assert device.failing_since

      # Still failing eight days on: removed.
      eight_days_ago = DateTime.add(DateTime.utc_now(:second), -8, :day)

      Repo.update_all(from(s in Subscription, where: s.id == ^device.id),
        set: [failing_since: eight_days_ago]
      )

      Throttle.reset()
      post(sam, general, "@Lee hi again")
      assert [{_, :mentions, {:sent, [500]}}] = done()
      refute Repo.get(Subscription, device.id)
    end

    test "a success clears the failures", %{sam: sam, lee: lee, general: general, push: push} do
      {device, _} = FakePush.subscribe(push, lee)
      Techat.Push.Subscriptions.failed(device)
      post(sam, general, "@Lee hi")
      assert [{_, :mentions, {:sent, [201]}}] = done()
      device = Repo.get!(Subscription, device.id)
      assert device.failures == 0 and is_nil(device.failing_since) and device.last_used_at
    end

    test "a redirect is not followed", %{sam: sam, lee: lee, general: general, push: push} do
      other = FakePush.start(:other_push)
      {device, _} = FakePush.subscribe(push, lee)
      FakePush.respond(push, {:redirect, other.url <> "/elsewhere"})
      post(sam, general, "@Lee hi")
      assert [{_, :mentions, {:sent, [301]}}] = done()
      assert_receive {:push_request, %{path: "/push/" <> _}}
      refute_receive {:push_request, _}, 200
      assert Repo.get!(Subscription, device.id).failures == 1
    end

    test "a slow push service does not hold up posting",
         %{sam: sam, lee: lee, general: general, push: push} do
      FakePush.subscribe(push, lee)
      test = self()

      FakePush.respond(push, fn _request ->
        send(test, {:holding, self()})
        # Held until the test lets go, so a post that waited for it could
        # not return first.
        receive do: (:release -> 201), after: (60_000 -> 201)
      end)

      post(sam, general, "@Lee first")
      assert_receive {:holding, holder}, 5_000

      # While the service holds the first push, another post returns: it
      # does not wait for the push (no clock is compared).
      second = Task.async(fn -> post(sam, general, "second, no mention") end)
      assert {:ok, _} = Task.yield(second, 30_000)
      assert Process.alive?(holder)
      send(holder, :release)
      outcomes = [done(), done()]
      assert [] in outcomes
      assert Enum.any?(outcomes, &match?([{_, :mentions, {:sent, [201]}}], &1))
    end
  end

  describe "endpoints" do
    test "an http endpoint, or one inside the network, is refused when saved",
         %{lee: lee} do
      put_push_config(allow_loopback: false, resolver: &fake_dns/1)
      browser = FakePush.browser()

      for endpoint <- [
            "http://push.example.com/x",
            "https://127.0.0.1/x",
            "https://10.1.2.3/x",
            "https://169.254.169.254/latest",
            "https://[::1]/x",
            "https://[fe80::1]/x",
            "https://[::ffff:10.0.0.1]/x",
            "https://inside.example/x",
            "https://half-inside.example/x",
            "https://nowhere.example/x",
            "ftp://push.example.com/x",
            "https://user@push.example.com/x",
            "not a url"
          ] do
        assert {:error, reason} =
                 Push.subscribe(scope(lee), FakePush.subscription_params(browser, endpoint)),
               endpoint

        assert reason in [:invalid, :private_address, :unresolved]
      end

      assert {:ok, _} =
               Push.subscribe(
                 scope(lee),
                 FakePush.subscription_params(browser, "https://push.example.com/x")
               )
    end

    test "a browser profile two people share hands its one endpoint to whoever turned it on last",
         %{sam: sam, lee: lee} do
      browser = FakePush.browser()
      endpoint = "https://push.example.com/shared-profile"
      put_push_config(allow_loopback: false, resolver: &fake_dns/1)

      {:ok, first} = Push.subscribe(scope(sam), FakePush.subscription_params(browser, endpoint))
      {:ok, second} = Push.subscribe(scope(lee), FakePush.subscription_params(browser, endpoint))

      refute Repo.get(Subscription, first.id)
      assert Repo.get!(Subscription, second.id).member_id == lee.id
      assert [%{endpoint: ^endpoint}] = Push.list_devices(scope(lee))
      assert Push.list_devices(scope(sam)) == []
    end

    test "another person's endpoint sent with other keys is refused and their device stays",
         %{sam: sam, lee: lee} do
      endpoint = "https://push.example.com/someone-elses"
      put_push_config(allow_loopback: false, resolver: &fake_dns/1)

      {:ok, sams} =
        Push.subscribe(scope(sam), FakePush.subscription_params(FakePush.browser(), endpoint))

      assert {:error, :endpoint_taken} =
               Push.subscribe(
                 scope(lee),
                 FakePush.subscription_params(FakePush.browser(), endpoint)
               )

      kept = Repo.get!(Subscription, sams.id)
      assert {kept.member_id, kept.p256dh, kept.auth} == {sam.id, sams.p256dh, sams.auth}
      assert Push.list_devices(scope(lee)) == []
    end

    test "a person's own endpoint sent with new keys replaces their device", %{lee: lee} do
      endpoint = "https://push.example.com/own"
      put_push_config(allow_loopback: false, resolver: &fake_dns/1)

      {:ok, old} =
        Push.subscribe(scope(lee), FakePush.subscription_params(FakePush.browser(), endpoint))

      browser = FakePush.browser()
      {:ok, new} = Push.subscribe(scope(lee), FakePush.subscription_params(browser, endpoint))

      refute Repo.get(Subscription, old.id)

      assert [%{id: id, p256dh: p256dh}] =
               Push.list_devices(scope(lee)) |> Enum.map(&Repo.get!(Subscription, &1.id))

      assert {id, p256dh} == {new.id, browser.public}
    end

    test "an endpoint inside the network is refused again when sent to",
         %{sam: sam, lee: lee, general: general} do
      browser = FakePush.browser()

      device =
        Repo.insert!(%Subscription{
          member_id: lee.id,
          endpoint: "https://inside.example/x",
          p256dh: browser.public,
          auth: browser.auth,
          name: "Saved before the name moved"
        })

      put_push_config(allow_loopback: false, resolver: &fake_dns/1)
      post(sam, general, "@Lee hi")
      assert [{_, :mentions, {:sent, [{:error, :private_address}]}}] = done()
      assert Repo.get!(Subscription, device.id).failures == 1
    end

    test "the special-purpose ranges are refused; ordinary global addresses pass" do
      for ip <- [
            {192, 88, 99, 1},
            {0x2002, 0x0808, 0x0808, 0, 0, 0, 0, 1},
            {0x2001, 0, 0x4136, 0xE378, 0x8000, 0x63BF, 0x3FFF, 0xFDD2},
            {0x2001, 2, 0, 0, 0, 0, 0, 1},
            {0x2001, 0x10, 0, 0, 0, 0, 0, 1},
            {0x2001, 0x20, 0, 0, 0, 0, 0, 1},
            {0x2001, 0x1FF, 0, 0, 0, 0, 0, 1},
            {0x3FFF, 0, 0, 0, 0, 0, 0, 1},
            {0x100, 0, 0, 0, 0, 0, 0, 1},
            {0x64, 0xFF9B, 1, 0, 0, 0, 0, 1},
            {198, 51, 100, 7},
            {203, 0, 113, 7},
            {192, 0, 2, 7},
            {0, 0, 0, 0, 0, 0, 0x0808, 0x0808}
          ] do
        refute Endpoint.public?(ip), inspect(ip)
      end

      for ip <- [
            {8, 8, 8, 8},
            {0x2606, 0x4700, 0x4700, 0, 0, 0, 0, 0x1111},
            {0x2001, 0x4860, 0, 0, 0, 0, 0, 0x8888},
            {0, 0, 0, 0, 0, 0xFFFF, 0x0808, 0x0808}
          ] do
        assert Endpoint.public?(ip), inspect(ip)
      end

      put_push_config(allow_loopback: false)
      browser = FakePush.browser()

      for endpoint <- [
            "https://[2002:808:808::1]/x",
            "https://[2001:0:4136:e378::1]/x",
            "https://192.88.99.1/x"
          ] do
        assert {:error, :private_address} =
                 Push.subscribe(
                   scope(member_fixture()),
                   FakePush.subscription_params(browser, endpoint)
                 )
      end
    end

    test "an origin is lower case, with an IPv6 host in brackets" do
      assert Endpoint.origin("https://[2001:DB8::1]:8443/p/1") == "https://[2001:db8::1]:8443"
      assert Endpoint.origin("https://[2606:4700::1111]/p/1") == "https://[2606:4700::1111]"
      assert Endpoint.origin("HTTPS://Push.Example.NET/p/1") == "https://push.example.net"
      assert Endpoint.origin("https://push.example.net:443/p") == "https://push.example.net"

      assert Techat.Push.Vapid.audience("https://[2001:DB8::1]:8443/x") ==
               "https://[2001:db8::1]:8443"

      assert Endpoint.authority("https", "2606:4700::1111", 443) == "[2606:4700::1111]"
      assert Endpoint.authority("http", "127.0.0.1", 4000) == "127.0.0.1:4000"
    end

    test "public and private addresses" do
      for ip <- [{8, 8, 8, 8}, {1, 1, 1, 1}, {0x2606, 0x4700, 0, 0, 0, 0, 0, 0x1111}] do
        assert Endpoint.public?(ip), inspect(ip)
      end

      for ip <- [
            {127, 0, 0, 1},
            {10, 0, 0, 1},
            {172, 16, 0, 1},
            {192, 168, 1, 1},
            {169, 254, 1, 1},
            {100, 64, 0, 1},
            {0, 0, 0, 0},
            {224, 0, 0, 1},
            {255, 255, 255, 255},
            {0, 0, 0, 0, 0, 0, 0, 1},
            {0, 0, 0, 0, 0, 0, 0, 0},
            {0xFC00, 0, 0, 0, 0, 0, 0, 1},
            {0xFE80, 0, 0, 0, 0, 0, 0, 1},
            {0, 0, 0, 0, 0, 0xFFFF, 0x7F00, 1},
            {0x64, 0xFF9B, 0, 0, 0, 0, 0x0A00, 1}
          ] do
        refute Endpoint.public?(ip), inspect(ip)
      end
    end
  end

  defp fake_dns("push.example.com"), do: [{93, 184, 216, 34}]
  defp fake_dns("inside.example"), do: [{10, 0, 0, 5}]
  defp fake_dns("half-inside.example"), do: [{93, 184, 216, 34}, {169, 254, 169, 254}]
  defp fake_dns(_host), do: []

  describe "devices" do
    test "a person cannot see, rename, remove or test someone else's device",
         %{sam: sam, lee: lee, push: push} do
      {device, _} = FakePush.subscribe(push, sam)

      assert Push.list_devices(scope(lee)) == []
      assert Push.get_device(scope(lee), device.id) == {:error, :not_found}

      assert Push.rename_device(scope(lee), device.id, %{"name" => "Mine"}) ==
               {:error, :not_found}

      assert Push.remove_device(scope(lee), device.id) == {:error, :not_found}
      assert Push.send_test(scope(lee), device.id) == {:error, :not_found}
      assert Push.device_for_endpoint(scope(lee), device.endpoint) == nil
      assert Repo.get!(Subscription, device.id).name == "Test phone"

      assert :ok = Push.send_test(scope(sam), device.id)
      assert [{_, :test, {:sent, [201]}}] = done()
    end

    test "at most ten devices a person", %{lee: lee, push: push} do
      for _ <- 1..10, do: FakePush.subscribe(push, lee)

      params = FakePush.subscription_params(FakePush.browser(), push.url <> "/push/eleventh")
      assert Push.subscribe(scope(lee), params) == {:error, :too_many}
      assert length(Push.list_devices(scope(lee))) == 10
    end

    test "a malformed subscription is refused", %{lee: lee, push: push} do
      browser = FakePush.browser()
      good = FakePush.subscription_params(browser, push.url <> "/push/1")

      for params <- [
            %{},
            Map.put(good, "endpoint", 7),
            Map.put(good, "keys", "text"),
            put_in(good, ["keys", "auth"], "short"),
            put_in(good, ["keys", "p256dh"], Base.url_encode64(<<4, 0::512>>, padding: false)),
            put_in(good, ["keys", "p256dh"], "not base64!"),
            Map.put(good, "endpoint", push.url <> "/" <> String.duplicate("a", 3_000))
          ] do
        assert {:error, :invalid} = Push.subscribe(scope(lee), params)
      end

      # A name the browser suggests that breaks the name rule is replaced.
      assert {:ok, device} = Push.subscribe(scope(lee), Map.put(good, "name", "\u202Eevil"))
      assert device.name == "This browser"
    end

    test "agents have no devices", %{sam: sam, push: push} do
      {agent, _} = agent_fixture(sam)
      params = FakePush.subscription_params(FakePush.browser(), push.url <> "/push/agent")
      assert Push.subscribe(scope(agent), params) == {:error, :not_found}
    end
  end

  describe "fair sending" do
    test "one person's hanging push service delays no one else, and nothing is dropped",
         %{owner: owner, sam: sam, lee: lee, general: general, push: push} do
      put_push_config(response_ms: 300, send_timeout_ms: 2_000)

      for _ <- 1..10,
          do: FakePush.subscribe(push, lee, "/push/lee-#{System.unique_integer([:positive])}")

      FakePush.subscribe(push, sam, "/push/sam")

      # Lee's push service takes every request and answers only after three
      # seconds, ten times the client's limit here (a minute in the report
      # this reproduces; shorter so the test does not wait at its end).
      FakePush.respond(push, fn
        %{path: "/push/lee-" <> _} -> receive do: (:never -> 201), after: (3_000 -> 201)
        _ -> 201
      end)

      # 60 threads, so each mention of Lee is its own conversation and
      # none is held back by the 30-second rule.
      put_push_config(enabled: false)
      parents = for n <- 1..60, do: post(owner, general, "Topic #{n}")
      put_push_config(response_ms: 300, send_timeout_ms: 2_000)

      for parent <- parents do
        {:ok, _} =
          Chat.create_message(scope(owner), general, %{
            "body" => "@Lee look",
            "parent_id" => parent.id
          })
      end

      {:ok, dm} = Chat.start_direct(scope(owner), [sam.id])
      {micros, _} = :timer.tc(fn -> post(owner, dm, "For Sam only") end)
      assert micros < 1_000_000

      # Sam's direct message arrives promptly.
      assert_receive {:push_request, %{path: "/push/sam"}}, 3_000

      outcomes =
        for _ <- 1..61 do
          assert_receive {:push_done, o}, 10_000
          o
        end

      results = List.flatten(outcomes)
      assert length(results) == 61
      assert Enum.all?(results, &match?({_, _, {:queued, _}}, &1))
      assert Techat.Push.Outbox.stats().dropped == 0

      # Lee's ten devices each timed out once and are on hold: the later
      # jobs skip them instead of waiting again.
      for _ <- 1..10, do: assert_receive({:push_request, %{path: "/push/lee-" <> _}}, 5_000)
      lee_id = lee.id

      sent =
        for _ <- 1..60 do
          assert_receive {:push_sent, ^lee_id, _, s}, 10_000
          s
        end

      assert Enum.count(List.flatten(sent), &(&1 == {:error, :timeout})) == 10
      assert Enum.count(List.flatten(sent), &(&1 == :on_hold)) == 590
      refute_received {:push_request, %{path: "/push/lee-" <> _}}
    end

    test "a hold doubles from five minutes to an hour, and a success clears it" do
      t0 = 1_000_000_000
      assert Techat.Push.Holds.hold(-1, t0) == 300
      assert Techat.Push.Holds.held?(-1, t0 + 299_000)
      refute Techat.Push.Holds.held?(-1, t0 + 300_000)

      assert Enum.map(1..5, fn _ -> Techat.Push.Holds.hold(-1, t0) end) == [
               600,
               1200,
               2400,
               3600,
               3600
             ]

      Techat.Push.Holds.clear(-1)
      refute Techat.Push.Holds.held?(-1, t0)
      assert Techat.Push.Holds.hold(-1, t0) == 300
    end

    test "a message with no one to notify is never handed over", %{sam: sam, general: general} do
      refute Techat.Push.Notifications.anyone?(general, post(sam, general, "No one named"))
      assert done() == []
      assert Techat.Push.Outbox.stats().running == 0
    end

    test "dropped notifications are logged once a minute with their number" do
      Techat.Push.Outbox.dropped(3)
      Techat.Push.Outbox.dropped(4)

      log =
        capture_log(fn ->
          send(Techat.Push.Outbox, :report)
          Techat.Push.Outbox.stats()
        end)

      assert log =~ "7 notifications were dropped in the last minute"
      assert Techat.Push.Outbox.stats().dropped == 0
    end
  end

  describe "one device's trouble" do
    test "a device whose key is not a point is removed; the person's other devices still get it",
         %{sam: sam, lee: lee, general: general, push: push} do
      {good, _} = FakePush.subscribe(push, lee)

      bad =
        Repo.insert!(%Subscription{
          member_id: lee.id,
          endpoint: push.url <> "/push/bad-key",
          p256dh: <<4, 0::512>>,
          auth: :crypto.strong_rand_bytes(16),
          name: "Broken"
        })

      post(sam, general, "@Lee hi")
      assert [{_, :mentions, {:sent, statuses}}] = done()
      assert Enum.sort_by(statuses, &is_integer/1) == [{:error, :invalid_keys}, 201]
      assert_receive {:push_request, %{path: "/push/" <> _}}
      refute Repo.get(Subscription, bad.id)
      assert Repo.get(Subscription, good.id)
    end

    test "an exception in the client is that device's failure alone",
         %{sam: sam, lee: lee, general: general, push: push} do
      put_push_config(resolver: fn _host -> raise "resolver broke" end)
      {good, _} = FakePush.subscribe(push, lee)
      browser = FakePush.browser()

      odd =
        Repo.insert!(%Subscription{
          member_id: lee.id,
          endpoint: "https://broken.example/x",
          p256dh: browser.public,
          auth: browser.auth,
          name: "Odd"
        })

      capture_log(fn ->
        post(sam, general, "@Lee hi")
        assert [{_, :mentions, {:sent, statuses}}] = done()
        assert Enum.sort_by(statuses, &is_integer/1) == [{:error, :crashed}, 201]
      end)

      assert Repo.get!(Subscription, odd.id).failures == 1
      assert Repo.get!(Subscription, good.id).failures == 0
    end
  end

  describe "a page loaded before the keys were replaced" do
    test "its subscription is refused", %{lee: lee, push: push} do
      params = FakePush.subscription_params(FakePush.browser(), push.url <> "/push/old")
      {other, _} = :crypto.generate_key(:ecdh, :prime256v1)
      stale = Map.put(params, "key", Base.url_encode64(other, padding: false))
      assert Push.subscribe(scope(lee), stale) == {:error, :stale_key}
      assert Push.subscribe(scope(lee), Map.delete(params, "key")) == {:error, :stale_key}
      assert {:ok, _} = Push.subscribe(scope(lee), params)
    end
  end

  describe "keys" do
    test "the key file is 0600, survives a restart unchanged, and never shows its private key" do
      keys = Keys.ensure!()
      %File.Stat{mode: mode} = File.stat!(Keys.path())
      assert Bitwise.band(mode, 0o777) == 0o600
      assert Keys.ensure!() == keys
      assert Keys.load!() == keys

      private = Base.url_encode64(keys.private_key, padding: false)
      refute inspect(keys) =~ private
      refute inspect(keys) =~ inspect(keys.private_key)
    end

    test "sending logs nothing of the private key", %{
      sam: sam,
      lee: lee,
      general: general,
      push: push
    } do
      FakePush.subscribe(push, lee)
      keys = Keys.load!()
      Logger.configure(level: :debug)

      log =
        capture_log(fn ->
          post(sam, general, "@Lee hi")
          done()
        end)

      Logger.configure(level: :warning)
      refute log =~ Base.url_encode64(keys.private_key, padding: false)
      refute log =~ Base.encode64(keys.private_key)
    end

    test "encryption refuses what one record cannot hold; the app's payloads stay far below" do
      browser = FakePush.browser()
      max = Encryption.max_plaintext()
      assert max == 4_079

      assert {:ok, body} =
               Encryption.encrypt(:binary.copy("a", max), browser.public, browser.auth)

      assert {:ok, _} = Encryption.decrypt(body, browser.private, browser.public, browser.auth)

      assert Encryption.encrypt(:binary.copy("a", max + 1), browser.public, browser.auth) ==
               {:error, :too_large}

      assert Encryption.encrypt("x", <<4, 0::512>>, browser.auth) == {:error, :invalid_key}
      assert Encryption.encrypt("x", browser.public, "short") == {:error, :invalid_key}
      assert Payload.max_bytes() == 3_000
    end

    test "encrypting and decrypting agree, and a wrong key cannot read it" do
      browser = FakePush.browser()
      {:ok, body} = Encryption.encrypt(~s({"title":"hi"}), browser.public, browser.auth)

      assert {:ok, ~s({"title":"hi"})} =
               Encryption.decrypt(body, browser.private, browser.public, browser.auth)

      other = FakePush.browser()
      assert :error = Encryption.decrypt(body, other.private, browser.public, browser.auth)
    end
  end

  describe "a paused install" do
    test "sends no push, a test included, until outbound is resumed",
         %{sam: sam, lee: lee, general: general, push: push} do
      {device, _} = FakePush.subscribe(push, lee)
      Techat.Instance.pause_outbound("restore")

      post(sam, general, "@Lee are you there?")
      assert [{_, :mentions, :paused}] = done()
      assert Push.send_test(scope(lee), device.id) == {:error, :paused}
      refute_receive {:push_request, _}, 200

      Techat.Instance.resume_outbound()
      post(sam, general, "@Lee now?")
      assert [{_, :mentions, {:sent, [201]}}] = done()
    end
  end

  test "direct alerts respect mentions and mute", %{sam: sam, lee: lee, push: push} do
    FakePush.subscribe(push, lee)
    {:ok, dm} = Chat.start_direct(scope(sam), [lee.id])
    {:ok, _} = Chat.set_notification_level(scope(lee), dm, "mentions")
    post(sam, dm, "Lunch?")
    assert [{_, :direct_messages, :switched_off}] = done()
    post(sam, dm, "@Lee lunch?")
    assert [{_, :direct_messages, {:sent, [201]}}] = done()
    {:ok, _} = Chat.set_notification_level(scope(lee), dm, "muted")
    post(sam, dm, "@Lee dinner?")
    assert [{_, :direct_messages, :switched_off}] = done()
  end

  test "a question addressed to you comes through at every room level", %{
    sam: sam,
    general: room,
    push: push
  } do
    FakePush.subscribe(push, sam)
    {agent, _} = agent_fixture(sam, %{name: "Claude", rooms: [room]})
    {:ok, _} = Chat.set_notification_level(scope(sam), room, "mentions")
    {:ok, _} = Questions.ask(scope(agent), room, %{"body" => "Ship it?"})
    assert [{_, :questions, {:sent, [201]}}] = done()
    {:ok, _} = Chat.set_notification_level(scope(sam), room, "muted")
    {:ok, _} = Questions.ask(scope(agent), room, %{"body" => "Any changes?"})
    assert [{_, :questions, {:sent, [201]}}] = done()
  end
end
