defmodule Techat.WebhooksTest do
  use Techat.DataCase

  alias Techat.{FakePush, Instance, Webhooks}
  alias Techat.Accounts.Scope
  alias Techat.Webhooks.{Signature, Target}

  describe "Signature (Standard Webhooks 1.0)" do
    # The test vector from the Standard Webhooks reference libraries.
    @secret "whsec_MfKQ9r8GKYqrTwjUPD8ILPZIo2LaLaSw"
    @id "msg_p5jXN8AQM9LWM0D4loKWxJek"
    @ts 1_614_265_330
    @body ~s({"test": 2432232314})
    @expected "g0hM9SsE+OTPJTGt/tmIKtSyZlE3uFJELVlNIOLJ1OE="

    test "signs as the reference libraries do" do
      assert Signature.sign(@secret, @id, @ts, @body) == @expected

      assert Signature.headers(@secret, @id, @ts, @body) == [
               {"webhook-id", @id},
               {"webhook-timestamp", "1614265330"},
               {"webhook-signature", "v1," <> @expected}
             ]
    end

    test "verifies a good signature among several, and refuses the rest" do
      ts = Integer.to_string(@ts)
      assert :ok = Signature.verify(@secret, @id, ts, "v1,bogus v1,#{@expected}", @body, @ts)

      assert {:error, :bad_signature} =
               Signature.verify(@secret, @id, ts, "v1,#{@expected}", @body <> " ", @ts)

      assert {:error, :bad_signature} =
               Signature.verify(@secret, "msg_other", ts, "v1,#{@expected}", @body, @ts)

      assert {:error, :stale} =
               Signature.verify(@secret, @id, ts, "v1,#{@expected}", @body, @ts + 301)

      assert {:error, :missing_headers} = Signature.verify(@secret, nil, ts, "v1,x", @body)
      assert {:error, :missing_headers} = Signature.verify(@secret, @id, "soon", "v1,x", @body)
    end

    test "a new secret is whsec_ and 32 random bytes" do
      "whsec_" <> encoded = Signature.new_secret()
      assert {:ok, bytes} = Base.decode64(encoded)
      assert byte_size(bytes) == 32
      assert Signature.new_secret() != Signature.new_secret()
    end
  end

  describe "Target (the SSRF guard)" do
    test "by default only https to public addresses" do
      assert {:ok, %Target{ip: {93, 184, 215, 14}}} =
               Target.check("https://93.184.215.14/hook", false)

      assert {:error, :invalid} = Target.check("http://93.184.215.14/hook", false)
      assert {:error, :invalid} = Target.check("ftp://93.184.215.14/hook", false)
      assert {:error, :invalid} = Target.check("https://user:pw@93.184.215.14/", false)

      for host <-
            ~w(127.0.0.1 10.0.0.5 192.168.1.10 172.16.0.1 100.100.1.1 [::1] [fd00::1]) do
        assert {:error, :private_address} = Target.check("https://#{host}/hook", false), host
      end
    end

    test "a name is refused if any address it resolves to is private" do
      Application.put_env(
        :techat,
        Techat.Webhooks,
        Keyword.put(Application.get_env(:techat, Techat.Webhooks), :resolver, fn
          "mixed.example" -> [{93, 184, 215, 14}, {10, 0, 0, 1}]
          "public.example" -> [{93, 184, 215, 14}]
          _ -> []
        end)
      )

      on_exit(fn ->
        Application.put_env(
          :techat,
          Techat.Webhooks,
          Keyword.delete(Application.get_env(:techat, Techat.Webhooks), :resolver)
        )
      end)

      assert {:ok, %Target{host: "public.example"}} =
               Target.check("https://public.example/x", false)

      assert {:error, :private_address} = Target.check("https://mixed.example/x", false)
      assert {:error, :unresolved} = Target.check("https://nowhere.example/x", false)
    end

    test "allow_private opens LAN, loopback and Tailscale, and http, but never link-local" do
      for host <- ~w(127.0.0.1 10.0.0.5 192.168.1.10 100.100.1.1 [::1] [fd7a:115c:a1e0::1]) do
        assert {:ok, _} = Target.check("http://#{host}:8080/hook", true), host
      end

      for host <- ~w(169.254.169.254 0.0.0.0 224.0.0.1 255.255.255.255 [fe80::1] [::]) do
        assert {:error, :blocked_address} = Target.check("http://#{host}/hook", true), host
      end
    end

    # Cloud metadata services outside the link-local ranges, and each way an
    # IPv6 address carries an IPv4 one: ::ffff:, ::, NAT64, 6to4 and Teredo
    # (the server, then the client, whose bits are inverted).
    @metadata ~w(100.100.100.200 168.63.129.16 192.0.0.192
                 [fd00:ec2::254] [fd00:ec2::23] [fd20:ce::254]
                 [::ffff:100.100.100.200] [::169.254.169.254]
                 [64:ff9b::a9fe:a9fe] [64:ff9b:1::a9fe:a9fe] [2002:a9fe:a9fe::1]
                 [2001:0:a9fe:a9fe::1] [2001:0:808:808::5601:5601])

    test "no webhook reaches a cloud metadata service, private addresses allowed or not" do
      for host <- ["169.254.169.254" | @metadata],
          scheme <- ["http", "https"],
          allow_private <- [true, false] do
        assert {:error, :blocked_address} =
                 Target.check("#{scheme}://#{host}/hook", allow_private),
               "#{scheme} #{host} #{allow_private}"
      end

      # Their neighbours, and a translated address that is itself allowed, still work.
      for host <- ~w(100.100.100.100 100.100.100.201 168.63.129.17 [fd00:ec3::254]
                     [64:ff9b::a00:5]) do
        assert {:ok, _} = Target.check("http://#{host}/hook", true), host
      end
    end

    test "a Link request goes through the same check" do
      for private <- [true, false] do
        assert {:error, :address_blocked} =
                 Techat.Link.HTTP.request("https://100.100.100.200", private, "GET", "/x", [], "")
      end
    end
  end

  describe "delivery" do
    setup do
      owner = owner_fixture(%{name: "Olive"})
      scope = Scope.for_member(owner)
      {:ok, general} = Techat.Chat.get_room(scope, "general")
      service = FakePush.start()
      %{owner: owner, scope: scope, general: general, service: service}
    end

    defp add(scope, service, attrs \\ %{}) do
      attrs =
        Map.merge(
          %{
            "name" => "onq",
            "url" => service.url <> "/in",
            "allow_private" => true,
            "events" => Webhooks.Webhook.events()
          },
          attrs
        )

      {:ok, webhook, secret} = Webhooks.add_webhook(scope, attrs)
      {webhook, secret}
    end

    test "a new message is sent, signed, with the instance id", ctx do
      {_webhook, secret} = add(ctx.scope, ctx.service, %{"events" => ["message.created"]})
      {:ok, message} = Techat.Chat.create_message(ctx.scope, ctx.general, %{"body" => "Hello"})

      assert_receive {:push_request, req}
      assert req.path == "/in"
      assert req.headers["content-type"] == "application/json"
      assert "msg_" <> _ = id = req.headers["webhook-id"]
      ts = req.headers["webhook-timestamp"]
      assert :ok = Signature.verify(secret, id, ts, req.headers["webhook-signature"], req.body)

      body = Jason.decode!(req.body)
      assert body["type"] == "message.created"
      assert body["instance_id"] == Instance.instance_id()
      assert body["data"]["message"]["id"] == message.id
      assert body["data"]["message"]["body"] == "Hello"
      assert body["data"]["message"]["author"]["name"] == "Olive"
      assert body["data"]["room"]["slug"] == "general"
      refute_receive {:push_request, _}, 50
    end

    test "a mention is also sent as mention.created", ctx do
      sam = member_fixture(%{name: "Sam"})
      add(ctx.scope, ctx.service, %{"events" => ["mention.created"]})
      {:ok, _} = Techat.Chat.create_message(ctx.scope, ctx.general, %{"body" => "Hi @Sam"})

      assert_receive {:push_request, req}
      body = Jason.decode!(req.body)
      assert body["type"] == "mention.created"
      assert [%{"id" => id, "name" => "Sam"}] = body["data"]["mentioned"]
      assert id == sam.id
    end

    test "nothing is sent while outbound deliveries are paused", ctx do
      add(ctx.scope, ctx.service)
      Instance.pause_outbound("restore")
      {:ok, _} = Techat.Chat.create_message(ctx.scope, ctx.general, %{"body" => "Quiet"})
      refute_receive {:push_request, _}, 100

      Instance.resume_outbound()
      {:ok, _} = Techat.Chat.create_message(ctx.scope, ctx.general, %{"body" => "Loud"})
      assert_receive {:push_request, _}
    end

    test "a 5xx is tried three times in all, a 4xx once", ctx do
      {webhook, _} = add(ctx.scope, ctx.service, %{"events" => ["message.created"]})
      FakePush.respond(ctx.service, 503)
      {:ok, _} = Techat.Chat.create_message(ctx.scope, ctx.general, %{"body" => "Retry"})

      ids =
        for _ <- 1..3 do
          assert_receive {:push_request, req}
          req.headers["webhook-id"]
        end

      # The same message each time, so a receiver can drop repeats.
      assert ids |> Enum.uniq() |> length() == 1
      refute_receive {:push_request, _}, 50
      assert %{last_status: 503, last_error: "HTTP 503"} = Repo.get!(Webhooks.Webhook, webhook.id)

      FakePush.respond(ctx.service, 410)
      {:ok, _} = Techat.Chat.create_message(ctx.scope, ctx.general, %{"body" => "Gone"})
      assert_receive {:push_request, _}
      refute_receive {:push_request, _}, 50
    end

    test "a webhook for one room hears only that room; direct messages never", ctx do
      sam = member_fixture(%{name: "Sam"})
      room = room_fixture(ctx.owner, %{"name" => "ops"})
      add(ctx.scope, ctx.service, %{"room_id" => room.id})

      {:ok, _} = Techat.Chat.create_message(ctx.scope, ctx.general, %{"body" => "elsewhere"})
      refute_receive {:push_request, _}, 50

      {:ok, _} = Techat.Chat.create_message(ctx.scope, room, %{"body" => "here"})
      assert_receive {:push_request, req}
      assert Jason.decode!(req.body)["data"]["message"]["body"] == "here"

      # An every-room webhook still skips a direct message.
      add(ctx.scope, ctx.service, %{"name" => "all"})
      {:ok, direct} = Techat.Chat.start_direct(ctx.scope, [sam.id])
      {:ok, _} = Techat.Chat.create_message(ctx.scope, direct, %{"body" => "private"})
      refute_receive {:push_request, _}, 50
    end

    test "a private address is refused unless allowed, when added", ctx do
      assert {:error, changeset} =
               Webhooks.add_webhook(ctx.scope, %{
                 "name" => "lan",
                 "url" => ctx.service.url,
                 "events" => ["message.created"]
               })

      assert "Use an https address (or http with private addresses allowed)." in errors_on(
               changeset
             ).url
    end

    test "the address is checked again at each send, and nothing is sent to a refused one",
         ctx do
      config = Application.get_env(:techat, Techat.Webhooks)
      on_exit(fn -> Application.put_env(:techat, Techat.Webhooks, config) end)

      resolve_to = fn ips ->
        Application.put_env(
          :techat,
          Techat.Webhooks,
          Keyword.put(config, :resolver, fn "hook.example" -> ips end)
        )
      end

      resolve_to.([{127, 0, 0, 1}])
      port = URI.parse(ctx.service.url).port

      {webhook, _} =
        add(ctx.scope, ctx.service, %{
          "url" => "http://hook.example:#{port}/in",
          "events" => ["message.created"]
        })

      {:ok, _} = Techat.Chat.create_message(ctx.scope, ctx.general, %{"body" => "Allowed"})
      assert_receive {:push_request, _}

      # The service is still the first address, so without the check at send
      # time this one would arrive too.
      resolve_to.([{127, 0, 0, 1}, {169, 254, 169, 254}])
      {:ok, _} = Techat.Chat.create_message(ctx.scope, ctx.general, %{"body" => "Refused"})
      refute_receive {:push_request, _}, 100

      # Neither the webhook nor its delivery suggests a setting that would
      # not help.
      delivery =
        Repo.one!(
          from(d in Webhooks.Delivery,
            where: d.webhook_id == ^webhook.id,
            order_by: [desc: d.id],
            limit: 1
          )
        )

      for text <- [Repo.get!(Webhooks.Webhook, webhook.id).last_error, delivery.result_text] do
        assert text == Target.refusal(:blocked_address)
        refute text =~ ~r/private/i
      end

      assert delivery.attempts == 1
    end

    test "adding a webhook to an address never allowed does not suggest allowing it", ctx do
      for url <- ["http://169.254.169.254/x", "https://100.100.100.200/x"],
          allow_private <- [true, false] do
        assert {:error, changeset} =
                 Webhooks.add_webhook(ctx.scope, %{
                   "name" => "blocked",
                   "url" => url,
                   "allow_private" => allow_private,
                   "events" => ["message.created"]
                 })

        assert errors_on(changeset).url == [Target.refusal(:blocked_address)]
      end

      # One that the setting would allow still says so.
      assert {:error, changeset} =
               Webhooks.add_webhook(ctx.scope, %{
                 "name" => "lan",
                 "url" => "https://10.0.0.5/x",
                 "events" => ["message.created"]
               })

      assert [error] = errors_on(changeset).url
      assert error =~ "Allow private addresses"
    end

    test "only an active owner manages webhooks, never through a token", ctx do
      sam = member_fixture(%{name: "Sam"})
      attrs = %{"name" => "x", "url" => ctx.service.url, "allow_private" => true}
      assert {:error, :not_found} = Webhooks.add_webhook(Scope.for_member(sam), attrs)

      token_scope = %{ctx.scope | token_scopes: ["read", "write", "admin"]}
      assert {:error, :not_found} = Webhooks.add_webhook(token_scope, attrs)
      assert Webhooks.list_webhooks(Scope.for_member(sam)) == []
    end

    test "rotating the secret signs with the new one", ctx do
      {webhook, old} = add(ctx.scope, ctx.service)
      {:ok, new} = Webhooks.rotate_secret(ctx.scope, webhook.id)
      assert new != old
      {:ok, _} = Techat.Chat.create_message(ctx.scope, ctx.general, %{"body" => "rotated"})
      assert_receive {:push_request, req}
      h = req.headers

      assert :ok =
               Signature.verify(
                 new,
                 h["webhook-id"],
                 h["webhook-timestamp"],
                 h["webhook-signature"],
                 req.body
               )

      assert {:error, :bad_signature} =
               Signature.verify(
                 old,
                 h["webhook-id"],
                 h["webhook-timestamp"],
                 h["webhook-signature"],
                 req.body
               )
    end

    test "work.updated fires only when status changes, not on hand-out, requeue or progress",
         ctx do
      add(ctx.scope, ctx.service, %{"events" => ["work.updated"]})
      {agent, _} = agent_fixture(ctx.owner, %{name: "Claude", rooms: [ctx.general]})
      {:ok, connector, _} = Techat.Work.add_connector(ctx.scope, %{"name" => "laptop"})
      msg = message_fixture(ctx.owner, ctx.general, "Run tests")

      # 1. Queued -> fires once
      {:ok, req} = Techat.Work.ask_to_start(ctx.scope, msg.id, agent.id)
      assert_receive {:push_request, r1}
      assert Jason.decode!(r1.body)["data"]["work"]["status"] == "queued"
      refute_receive {:push_request, _}, 50

      # 2. Hand-out -> no webhook
      {:ok, _req, _claim1} = Techat.Work.take(connector, 0)
      refute_receive {:push_request, _}, 50

      # 3. Hand-out expires and requeues -> no webhook
      Techat.Work.sweep(DateTime.add(DateTime.utc_now(:second), 180))
      refute_receive {:push_request, _}, 50

      # 4. Second hand-out -> no webhook
      {:ok, _req, claim2} = Techat.Work.take(connector, 0)
      refute_receive {:push_request, _}, 50

      # 5. Started -> fires once
      {:ok, _} = Techat.Work.report_started(connector, req.id, claim2)
      assert_receive {:push_request, r2}
      assert Jason.decode!(r2.body)["data"]["work"]["status"] == "started"
      refute_receive {:push_request, _}, 50

      # 6. Progress heartbeats -> no webhooks
      {:ok, _} = Techat.Work.report_progress(connector, req.id, claim2, "info", "running 1m")
      {:ok, _} = Techat.Work.report_progress(connector, req.id, claim2, "info", "running 2m")
      refute_receive {:push_request, _}, 50

      # 7. Finished -> fires once
      {:ok, _} = Techat.Work.report_finished(connector, req.id, claim2, 0)
      assert_receive {:push_request, r3}
      assert Jason.decode!(r3.body)["data"]["work"]["status"] == "finished"
      refute_receive {:push_request, _}, 50
    end

    test "a webhook for a private room stops sending after its creator leaves the room", ctx do
      sam = member_fixture(%{name: "Sam"})
      room = room_fixture(ctx.owner, %{"name" => "hiring", "kind" => "private"})
      {:ok, _} = Techat.Chat.add_member(ctx.scope, room.id, sam.id)
      add(ctx.scope, ctx.service, %{"room_id" => room.id, "events" => ["message.created"]})

      {:ok, _} = Techat.Chat.create_message(Scope.for_member(sam), room, %{"body" => "Before"})
      assert_receive {:push_request, _}

      {:ok, _} = Techat.Chat.leave_room(ctx.scope, room.id)
      {:ok, _} = Techat.Chat.create_message(Scope.for_member(sam), room, %{"body" => "After"})
      refute_receive {:push_request, _}, 50
    end

    test "message.updated is sent, signed, includes edited_at, and skips no-op edits, DMs, paused and unticked",
         ctx do
      sam = member_fixture(%{name: "Sam"})

      # Default form events do not include message.updated or message.deleted.
      default_events = Ecto.Changeset.get_field(Webhooks.change_webhook(), :events)
      refute "message.updated" in default_events
      refute "message.deleted" in default_events

      # An unticked webhook does not receive message.updated.
      add(ctx.scope, ctx.service, %{"name" => "unticked", "events" => ["message.created"]})

      {_w, secret} =
        add(ctx.scope, ctx.service, %{"name" => "edits", "events" => ["message.updated"]})

      {:ok, msg} = Techat.Chat.create_message(ctx.scope, ctx.general, %{"body" => "Original"})
      assert_receive {:push_request, created_req}
      assert Jason.decode!(created_req.body)["type"] == "message.created"
      refute_receive {:push_request, _}, 50

      # No visible change sends nothing.
      {:ok, _} = Techat.Chat.update_message(ctx.scope, msg.id, %{"body" => "Original"})
      refute_receive {:push_request, _}, 50

      # Real edit sends message.updated with edited_at and valid signature.
      {:ok, updated} = Techat.Chat.update_message(ctx.scope, msg.id, %{"body" => "Revised"})
      assert_receive {:push_request, req}
      h = req.headers

      assert :ok =
               Signature.verify(
                 secret,
                 h["webhook-id"],
                 h["webhook-timestamp"],
                 h["webhook-signature"],
                 req.body
               )

      body = Jason.decode!(req.body)
      assert body["type"] == "message.updated"
      assert body["data"]["message"]["id"] == updated.id
      assert body["data"]["message"]["body"] == "Revised"
      assert body["data"]["message"]["edited_at"] == DateTime.to_iso8601(updated.edited_at)
      assert body["data"]["room"]["slug"] == "general"
      refute_receive {:push_request, _}, 50

      # Paused install skips message.updated.
      Instance.pause_outbound("manual")
      {:ok, _} = Techat.Chat.update_message(ctx.scope, msg.id, %{"body" => "While paused"})
      refute_receive {:push_request, _}, 50
      Instance.resume_outbound()

      # Direct message edits never fire.
      {:ok, direct} = Techat.Chat.start_direct(ctx.scope, [sam.id])
      {:ok, dm_msg} = Techat.Chat.create_message(ctx.scope, direct, %{"body" => "DM"})
      {:ok, _} = Techat.Chat.update_message(ctx.scope, dm_msg.id, %{"body" => "DM edited"})
      refute_receive {:push_request, _}, 50
    end

    test "message.deleted is sent, signed, never carries the body, and skips DMs, paused and unticked",
         ctx do
      sam = member_fixture(%{name: "Sam"})
      add(ctx.scope, ctx.service, %{"name" => "unticked", "events" => ["message.created"]})

      {_w, secret} =
        add(ctx.scope, ctx.service, %{"name" => "deletes", "events" => ["message.deleted"]})

      {:ok, parent} = Techat.Chat.create_message(ctx.scope, ctx.general, %{"body" => "Parent"})
      assert_receive {:push_request, _}

      {:ok, reply} =
        Techat.Chat.create_message(ctx.scope, ctx.general, %{
          "body" => "Secret removed text 999",
          "parent_id" => parent.id
        })

      assert_receive {:push_request, _}

      {:ok, deleted} = Techat.Chat.delete_message(ctx.scope, reply.id)
      assert_receive {:push_request, req}
      h = req.headers

      assert :ok =
               Signature.verify(
                 secret,
                 h["webhook-id"],
                 h["webhook-timestamp"],
                 h["webhook-signature"],
                 req.body
               )

      refute req.body =~ "Secret removed text 999"
      body = Jason.decode!(req.body)
      assert body["type"] == "message.deleted"

      assert body["data"]["message"] == %{
               "id" => deleted.id,
               "parent_id" => parent.id,
               "deleted_at" => DateTime.to_iso8601(deleted.deleted_at)
             }

      assert body["data"]["room"]["slug"] == "general"
      refute_receive {:push_request, _}, 50

      # Paused install skips message.deleted.
      Instance.pause_outbound("manual")
      {:ok, _} = Techat.Chat.delete_message(ctx.scope, parent.id)
      refute_receive {:push_request, _}, 50
      Instance.resume_outbound()

      # Direct message deletes never fire.
      {:ok, direct} = Techat.Chat.start_direct(ctx.scope, [sam.id])
      {:ok, dm_msg} = Techat.Chat.create_message(ctx.scope, direct, %{"body" => "DM"})
      {:ok, _} = Techat.Chat.delete_message(ctx.scope, dm_msg.id)
      refute_receive {:push_request, _}, 50
    end

    test "send_test_event sends signed webhook.test, records delivery, never retries, respects pause and limits",
         ctx do
      sam = member_fixture(%{name: "Sam"})
      {webhook, secret} = add(ctx.scope, ctx.service, %{"events" => ["message.created"]})

      # Owner-only, never via token.
      assert {:error, :not_found} = Webhooks.send_test_event(Scope.for_member(sam), webhook.id)

      token_scope = %{ctx.scope | token_scopes: ["read", "write", "admin"]}
      assert {:error, :not_found} = Webhooks.send_test_event(token_scope, webhook.id)

      # Refused while paused.
      Instance.pause_outbound("manual")
      assert {:error, :paused} = Webhooks.send_test_event(ctx.scope, webhook.id)
      Instance.resume_outbound()

      # Sends signed webhook.test and records a delivered test row with no stored payload.
      assert {:ok, delivery} = Webhooks.send_test_event(ctx.scope, webhook.id)
      assert_receive {:push_request, req}
      h = req.headers

      assert :ok =
               Signature.verify(
                 secret,
                 h["webhook-id"],
                 h["webhook-timestamp"],
                 h["webhook-signature"],
                 req.body
               )

      body = Jason.decode!(req.body)
      assert body["type"] == "webhook.test"
      assert body["data"]["webhook"] == %{"id" => webhook.id, "name" => webhook.name}
      assert is_binary(body["data"]["sent_at"])

      assert delivery.event_type == "webhook.test"
      assert delivery.status == "delivered"
      assert delivery.http_status == 201
      assert delivery.result_text == "201"
      assert delivery.attempts == 1
      assert delivery.is_test == true
      assert is_nil(delivery.subject_type)
      assert is_nil(delivery.subject_id)

      # Failing test event is never retried and does not update webhook.last_error.
      FakePush.respond(ctx.service, 500)
      assert {:ok, failed_test} = Webhooks.send_test_event(ctx.scope, webhook.id)
      assert_receive {:push_request, _}
      refute_receive {:push_request, _}, 50
      assert failed_test.status == "failed"
      assert failed_test.result_text == "answered 500"
      assert failed_test.attempts == 1
      assert is_nil(Repo.get!(Webhooks.Webhook, webhook.id).last_error)

      # Test delivery cannot be retried.
      assert {:error, :not_found} = Webhooks.retry_delivery(ctx.scope, failed_test.id)

      # A redirect is not followed, and the row says what to do about it.
      FakePush.respond(ctx.service, {:redirect, "http://127.0.0.1:1/elsewhere"})
      assert {:ok, redirected} = Webhooks.send_test_event(ctx.scope, webhook.id)
      assert_receive {:push_request, _}
      assert redirected.status == "failed"

      assert redirected.result_text ==
               "answered 301: techat does not follow redirects; give the final address"

      # Rate-limited per owner via ActionLimiter.
      prev = Application.get_env(:techat, Techat.Chat.ActionLimiter, [])

      Application.put_env(
        :techat,
        Techat.Chat.ActionLimiter,
        limits: [webhook_test: {1, 60}]
      )

      Techat.Chat.ActionLimiter.reset()

      on_exit(fn ->
        Application.put_env(:techat, Techat.Chat.ActionLimiter, prev)
        Techat.Chat.ActionLimiter.reset()
      end)

      assert {:ok, _} = Webhooks.send_test_event(ctx.scope, webhook.id)
      assert_receive {:push_request, _}
      assert {:error, :too_fast} = Webhooks.send_test_event(ctx.scope, webhook.id)
    end

    test "retry_delivery reuses the same event_id, rebuilds current payload, and is owner-only",
         ctx do
      sam = member_fixture(%{name: "Sam"})
      {_webhook, _} = add(ctx.scope, ctx.service, %{"events" => ["message.created"]})
      FakePush.respond(ctx.service, 500)

      {:ok, msg} = Techat.Chat.create_message(ctx.scope, ctx.general, %{"body" => "Flaky"})
      for _ <- 1..3, do: assert_receive({:push_request, _})

      [%{deliveries: [delivery]}] = Webhooks.list_webhooks(ctx.scope)
      assert delivery.status == "failed"
      assert delivery.attempts == 3
      assert delivery.result_text == "answered 500"
      assert delivery.subject_type == "message"
      assert delivery.subject_id == msg.id
      assert delivery.retryable == true

      # Owner-only, never via token, refused while paused.
      assert {:error, :not_found} = Webhooks.retry_delivery(Scope.for_member(sam), delivery.id)
      token_scope = %{ctx.scope | token_scopes: ["read", "write", "admin"]}
      assert {:error, :not_found} = Webhooks.retry_delivery(token_scope, delivery.id)

      Instance.pause_outbound("manual")
      assert {:error, :paused} = Webhooks.retry_delivery(ctx.scope, delivery.id)
      Instance.resume_outbound()

      # Edit the message before Retry: Retry rebuilds current state under the original event_id.
      {:ok, _} = Techat.Chat.update_message(ctx.scope, msg.id, %{"body" => "Current text"})

      FakePush.respond(ctx.service, 200)
      assert :ok = Webhooks.retry_delivery(ctx.scope, delivery.id)
      assert_receive {:push_request, req}
      assert req.headers["webhook-id"] == delivery.event_id
      assert Jason.decode!(req.body)["data"]["message"]["body"] == "Current text"

      [%{deliveries: [updated]}] = Webhooks.list_webhooks(ctx.scope)
      assert updated.id == delivery.id
      assert updated.status == "delivered"
      assert updated.result_text == "200"
      assert updated.attempts == 4
      assert updated.retryable == false

      # Already delivered row cannot be retried again.
      assert {:error, :not_found} = Webhooks.retry_delivery(ctx.scope, delivery.id)
    end

    test "removed message cannot be retried as created or updated; message.deleted still retries",
         ctx do
      {_webhook, _} =
        add(ctx.scope, ctx.service, %{
          "events" => ["message.created", "message.updated", "message.deleted"]
        })

      FakePush.respond(ctx.service, 500)
      {:ok, msg} = Techat.Chat.create_message(ctx.scope, ctx.general, %{"body" => "Secret body"})
      for _ <- 1..3, do: assert_receive({:push_request, _})

      {:ok, _} = Techat.Chat.update_message(ctx.scope, msg.id, %{"body" => "Edited secret"})
      for _ <- 1..3, do: assert_receive({:push_request, _})

      # Remove the message (its message.deleted delivery also fails 3 times while receiver is 500).
      {:ok, _} = Techat.Chat.delete_message(ctx.scope, msg.id)
      for _ <- 1..3, do: assert_receive({:push_request, _})

      [%{deliveries: deliveries}] = Webhooks.list_webhooks(ctx.scope)
      created = Enum.find(deliveries, &(&1.event_type == "message.created"))
      updated = Enum.find(deliveries, &(&1.event_type == "message.updated"))
      deleted = Enum.find(deliveries, &(&1.event_type == "message.deleted"))

      assert created.retryable == false
      assert created.retry_note == "Its message was removed."
      assert updated.retryable == false
      assert updated.retry_note == "Its message was removed."
      assert deleted.retryable == true

      FakePush.respond(ctx.service, 200)
      assert {:error, :message_removed} = Webhooks.retry_delivery(ctx.scope, created.id)
      assert {:error, :message_removed} = Webhooks.retry_delivery(ctx.scope, updated.id)
      refute_receive {:push_request, _}, 50

      # message.deleted rebuilds from the id alone and never carries body text.
      assert :ok = Webhooks.retry_delivery(ctx.scope, deleted.id)
      assert_receive {:push_request, req}
      assert req.headers["webhook-id"] == deleted.event_id
      refute req.body =~ "Secret"
      assert Jason.decode!(req.body)["type"] == "message.deleted"
    end

    test "failed delivery for a private room cannot be retried after creator leaves the room",
         ctx do
      sam = member_fixture(%{name: "Sam"})
      room = room_fixture(ctx.owner, %{"name" => "hiring", "kind" => "private"})
      {:ok, _} = Techat.Chat.add_member(ctx.scope, room.id, sam.id)
      add(ctx.scope, ctx.service, %{"room_id" => room.id, "events" => ["message.created"]})

      FakePush.respond(ctx.service, 500)
      {:ok, _} = Techat.Chat.create_message(Scope.for_member(sam), room, %{"body" => "Private"})
      for _ <- 1..3, do: assert_receive({:push_request, _})

      # Creator leaves the private room.
      {:ok, _} = Techat.Chat.leave_room(ctx.scope, room.id)

      [%{deliveries: [failed]}] = Webhooks.list_webhooks(ctx.scope)
      assert failed.retryable == false

      FakePush.respond(ctx.service, 200)
      assert {:error, :not_found} = Webhooks.retry_delivery(ctx.scope, failed.id)
      refute_receive {:push_request, _}, 50
    end

    test "automatic retries re-check deletion before the next try and stop with skipped", ctx do
      add(ctx.scope, ctx.service, %{"events" => ["message.updated"]})
      {:ok, msg} = Techat.Chat.create_message(ctx.scope, ctx.general, %{"body" => "Start"})

      prev = Application.get_env(:techat, Techat.Webhooks, [])
      parent = self()

      # Between try 1 (500) and try 2, remove the message so try 2 must skip instead of sending.
      Application.put_env(
        :techat,
        Techat.Webhooks,
        Keyword.put(prev, :wait_fn, fn _delay ->
          {:ok, _} = Techat.Chat.delete_message(ctx.scope, msg.id)
          send(parent, :deleted_between_tries)
        end)
      )

      on_exit(fn -> Application.put_env(:techat, Techat.Webhooks, prev) end)

      FakePush.respond(ctx.service, 500)
      {:ok, _} = Techat.Chat.update_message(ctx.scope, msg.id, %{"body" => "Should not retry"})

      # Only try 1 was sent; try 2 saw the message was removed and stopped.
      assert_receive {:push_request, _}
      assert_receive :deleted_between_tries
      refute_receive {:push_request, _}, 50

      [%{deliveries: [delivery]}] = Webhooks.list_webhooks(ctx.scope)
      assert delivery.status == "failed"
      assert delivery.result_text == "Its message was removed."
      assert delivery.attempts == 1
      assert delivery.retryable == false
      assert is_nil(delivery.retry_note)
    end

    test "work.updated keeps its triggering status across automatic retries and manual Retry",
         ctx do
      add(ctx.scope, ctx.service, %{"events" => ["work.updated"]})
      {agent, _} = agent_fixture(ctx.owner, %{name: "Claude", rooms: [ctx.general]})
      {:ok, connector, _} = Techat.Work.add_connector(ctx.scope, %{"name" => "laptop"})
      msg = message_fixture(ctx.owner, ctx.general, "Build")

      {:ok, req} = Techat.Work.ask_to_start(ctx.scope, msg.id, agent.id)
      assert_receive {:push_request, queued_req}
      assert Jason.decode!(queued_req.body)["data"]["work"]["status"] == "queued"

      {:ok, _req, claim} = Techat.Work.take(connector, 0)

      prev = Application.get_env(:techat, Techat.Webhooks, [])

      # When `started` fails try 1, finish the work before try 2 and let receiver recover.
      Application.put_env(
        :techat,
        Techat.Webhooks,
        Keyword.put(prev, :wait_fn, fn _delay ->
          Application.put_env(:techat, Techat.Webhooks, prev)
          FakePush.respond(ctx.service, 200)
          {:ok, _} = Techat.Work.report_finished(connector, req.id, claim, 0)
        end)
      )

      on_exit(fn -> Application.put_env(:techat, Techat.Webhooks, prev) end)

      FakePush.respond(ctx.service, 500)
      {:ok, _} = Techat.Work.report_started(connector, req.id, claim)

      # We receive: try 1 of started (500), finished (200), and try 2 of started (200).
      reqs =
        for _ <- 1..3 do
          assert_receive {:push_request, r}
          r
        end

      by_status =
        reqs
        |> Enum.map(&{&1.headers["webhook-id"], Jason.decode!(&1.body)["data"]["work"]["status"]})
        |> Enum.uniq()

      # Exactly two distinct event ids: one for started, one for finished (never finished twice).
      assert length(by_status) == 2
      assert Enum.sort(Enum.map(by_status, &elem(&1, 1))) == ["finished", "started"]
    end

    test "when the webhook task supervisor is full, delivery ends failed and can be retried",
         ctx do
      add(ctx.scope, ctx.service, %{"events" => ["message.created"]})

      prev = Application.get_env(:techat, Techat.Webhooks, [])

      Application.put_env(
        :techat,
        Techat.Webhooks,
        prev
        |> Keyword.put(:inline, false)
        |> Keyword.put(:start_task_fn, fn _fun -> {:error, :max_children} end)
      )

      on_exit(fn -> Application.put_env(:techat, Techat.Webhooks, prev) end)

      {:ok, _} = Techat.Chat.create_message(ctx.scope, ctx.general, %{"body" => "Busy"})
      refute_receive {:push_request, _}, 50

      [%{deliveries: [delivery]}] = Webhooks.list_webhooks(ctx.scope)
      assert delivery.status == "failed"
      assert delivery.result_text == "not started: too many deliveries in progress"
      assert delivery.retryable == true

      # Retrying while still full returns {:error, :overloaded} and leaves it failed/retryable.
      assert {:error, :overloaded} = Webhooks.retry_delivery(ctx.scope, delivery.id)
      reloaded = Repo.get!(Webhooks.Delivery, delivery.id)
      assert reloaded.status == "failed"
      assert reloaded.result_text == "not started: too many deliveries in progress"

      # Once capacity clears, Retry succeeds with the same event_id.
      Application.put_env(:techat, Techat.Webhooks, prev)
      assert :ok = Webhooks.retry_delivery(ctx.scope, delivery.id)
      assert_receive {:push_request, req}
      assert req.headers["webhook-id"] == delivery.event_id
    end

    test "mention.created whose mention is edited out is not retryable and explains why", ctx do
      _sam = member_fixture(%{name: "Sam"})
      add(ctx.scope, ctx.service, %{"events" => ["mention.created"]})
      FakePush.respond(ctx.service, 500)

      {:ok, msg} = Techat.Chat.create_message(ctx.scope, ctx.general, %{"body" => "Hi @Sam"})
      for _ <- 1..3, do: assert_receive({:push_request, _})

      # Remove the mention via edit.
      {:ok, _} = Techat.Chat.update_message(ctx.scope, msg.id, %{"body" => "Hi everyone"})

      [%{deliveries: [delivery]}] = Webhooks.list_webhooks(ctx.scope)
      assert delivery.retryable == false
      assert delivery.retry_note == "The message no longer mentions anyone."
      assert {:error, :no_mentions} = Webhooks.retry_delivery(ctx.scope, delivery.id)
    end

    test "an owner not in a private room sees no subject note and cannot retry its deliveries",
         ctx do
      other_owner = owner_fixture(%{name: "Other"})
      other_scope = Scope.for_member(other_owner)
      room = room_fixture(ctx.owner, %{"name" => "secret-ops", "kind" => "private"})
      add(ctx.scope, ctx.service, %{"room_id" => room.id, "events" => ["message.created"]})

      FakePush.respond(ctx.service, 500)
      {:ok, msg} = Techat.Chat.create_message(ctx.scope, room, %{"body" => "Top secret"})
      for _ <- 1..3, do: assert_receive({:push_request, _})
      {:ok, _} = Techat.Chat.delete_message(ctx.scope, msg.id)

      # Owner who is in the room sees the removal note.
      [%{deliveries: [owner_view]}] = Webhooks.list_webhooks(ctx.scope)
      assert owner_view.retry_note == "Its message was removed."

      # Another owner who is NOT in the private room sees no note and cannot retry.
      [%{deliveries: [other_view]}] = Webhooks.list_webhooks(other_scope)
      assert other_view.retryable == false
      assert is_nil(other_view.retry_note)
      refute other_view.result_text =~ "removed"
      assert {:error, :not_found} = Webhooks.retry_delivery(other_scope, other_view.id)
    end

    test "list_webhooks uses a fixed small query count even with 20 private webhooks and 100 failed deliveries",
         ctx do
      room = room_fixture(ctx.owner, %{"name" => "private-scale", "kind" => "private"})
      {:ok, msg} = Techat.Chat.create_message(ctx.scope, room, %{"body" => "Scale"})
      now = DateTime.utc_now(:second)

      for i <- 1..20 do
        {w, _} =
          add(ctx.scope, ctx.service, %{
            "name" => "hook-#{i}",
            "room_id" => room.id,
            "events" => ["message.created"]
          })

        for j <- 1..5 do
          Repo.insert!(%Webhooks.Delivery{
            webhook_id: w.id,
            event_id: "msg_scale_#{i}_#{j}",
            event_type: "message.created",
            subject_type: "message",
            subject_id: msg.id,
            status: "failed",
            http_status: 500,
            result_text: "answered 500",
            attempts: 3,
            is_test: false,
            attempted_at: now,
            inserted_at: now
          })
        end
      end

      counter = :counters.new(1, [])
      handler_id = "webhooks-query-count-#{System.unique_integer()}"

      :telemetry.attach(
        handler_id,
        [:techat, :repo, :query],
        fn _event, _meas, _meta, _cfg -> :counters.add(counter, 1, 1) end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      webhooks = Webhooks.list_webhooks(ctx.scope)
      assert length(webhooks) == 20
      assert Enum.all?(webhooks, &(length(&1.deliveries) == 5))
      assert :counters.get(counter, 1) <= 10
    end

    test "fail_interrupted_deliveries_on_boot returns :ignore and Sweeper.init leaves pending rows alone",
         ctx do
      {webhook, _} = add(ctx.scope, ctx.service, %{"events" => ["message.created"]})
      {:ok, msg} = Techat.Chat.create_message(ctx.scope, ctx.general, %{"body" => "In flight"})
      assert_receive {:push_request, _}

      now = DateTime.utc_now(:second)

      pending =
        Repo.insert!(%Webhooks.Delivery{
          webhook_id: webhook.id,
          event_id: "msg_inflight_1",
          event_type: "message.created",
          subject_type: "message",
          subject_id: msg.id,
          status: "pending",
          attempts: 0,
          is_test: false,
          inserted_at: now
        })

      # Sweeper init must NOT fail in-flight pending deliveries.
      assert {:ok, nil} = Techat.Retention.Sweeper.init([])
      assert Repo.get!(Webhooks.Delivery, pending.id).status == "pending"

      # Boot-only step marks them failed and returns :ignore.
      assert :ignore = Webhooks.fail_interrupted_deliveries_on_boot()
      reloaded = Repo.get!(Webhooks.Delivery, pending.id)
      assert reloaded.status == "failed"
      assert reloaded.result_text == "interrupted by a restart"
    end

    test "fail_interrupted_deliveries_on_boot does nothing on a database not yet migrated (#170)" do
      # A v1.3.0 database in dev, which does not migrate at start: the step
      # must let the server start so Phoenix can say to run the migrations.
      # SQLite rolls the drop back with the test's transaction.
      Repo.query!("DROP TABLE webhook_deliveries")
      assert :ignore = Webhooks.fail_interrupted_deliveries_on_boot()
    end

    test "fail_interrupted_deliveries marks pending rows as failed so they can be retried", ctx do
      {webhook, _} = add(ctx.scope, ctx.service, %{"events" => ["message.created"]})
      {:ok, msg} = Techat.Chat.create_message(ctx.scope, ctx.general, %{"body" => "Restart test"})
      assert_receive {:push_request, _}

      now = DateTime.utc_now(:second)

      pending =
        Repo.insert!(%Webhooks.Delivery{
          webhook_id: webhook.id,
          event_id: "msg_interrupted_test_1",
          event_type: "message.created",
          subject_type: "message",
          subject_id: msg.id,
          status: "pending",
          attempts: 0,
          is_test: false,
          inserted_at: now
        })

      assert Webhooks.fail_interrupted_deliveries() == 1

      reloaded = Repo.get!(Webhooks.Delivery, pending.id)
      assert reloaded.status == "failed"
      assert reloaded.result_text == "interrupted by a restart"

      assert :ok = Webhooks.retry_delivery(ctx.scope, pending.id)
      assert_receive {:push_request, req}
      assert req.headers["webhook-id"] == "msg_interrupted_test_1"
      assert Jason.decode!(req.body)["data"]["message"]["body"] == "Restart test"
    end
  end
end
