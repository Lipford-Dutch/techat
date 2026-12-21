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
            ~w(127.0.0.1 10.0.0.5 192.168.1.10 172.16.0.1 100.100.1.1 169.254.169.254 [::1] [fd00::1]) do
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
        assert {:error, :private_address} = Target.check("http://#{host}/hook", true), host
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
  end
end
