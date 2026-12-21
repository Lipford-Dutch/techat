defmodule TechatWeb.RoomAlertControllerTest do
  use TechatWeb.ConnCase

  import Ecto.Query

  alias Techat.{RoomAlerts, Repo}
  alias Techat.Accounts.Scope
  alias Techat.Chat.Message
  alias Techat.Webhooks.Signature

  setup do
    owner = owner_fixture(%{name: "Olive"})
    scope = Scope.for_member(owner)
    room = room_fixture(owner, %{"name" => "ops"})

    {:ok, hook, secrets} =
      RoomAlerts.add_hook(scope, %{"name" => "onq alerts", "room_id" => "#{room.id}"})

    %{
      owner: owner,
      scope: scope,
      room: room,
      hook: hook,
      secret: secrets.secret,
      token: secrets.token
    }
  end

  defp alert(conn, id, body, headers) do
    raw = if is_binary(body), do: body, else: Jason.encode!(body)

    headers
    |> Enum.reduce(conn, fn {k, v}, c -> put_req_header(c, k, v) end)
    |> put_req_header("content-type", "application/json")
    |> dispatch(TechatWeb.Endpoint, :post, "/hooks/alerts/#{id}", raw)
  end

  defp signed(secret, body, opts \\ []) do
    raw = if is_binary(body), do: body, else: Jason.encode!(body)
    id = Keyword.get(opts, :id, Signature.new_id())
    ts = Keyword.get(opts, :ts, System.system_time(:second))
    {raw, Signature.headers(secret, id, ts, raw)}
  end

  @onq %{
    "source" => "onq",
    "title" => "Deploy failed",
    "severity" => "warning",
    "body" => "Stopped at step 3.",
    "url" => "https://onq.example/runs/42",
    "fields" => %{"Service" => "api", "Attempt" => 2}
  }

  test "a signed alert is posted by the hook's agent as a calm message", ctx do
    {raw, headers} = signed(ctx.secret, @onq)
    conn = alert(build_conn(), ctx.hook.id, raw, headers)
    assert %{"message_id" => id} = json_response(conn, 201)

    message = Repo.get!(Message, id)
    assert message.author_id == ctx.hook.agent_id
    assert message.room_id == ctx.room.id

    assert message.body ==
             "**Warning · Deploy failed**\n\nStopped at step 3.\n\n" <>
               "- Attempt: 2\n- Service: api\n\n[Open in onq](https://onq.example/runs/42)"

    assert %{last_used_at: %DateTime{}} = Repo.get!(RoomAlerts.Hook, ctx.hook.id)
  end

  test "a Standard Webhooks envelope is read from its data", ctx do
    {raw, headers} =
      signed(ctx.secret, %{
        "type" => "alert",
        "data" => %{"title" => "Backup done", "severity" => "resolved"}
      })

    assert %{"message_id" => id} =
             json_response(alert(build_conn(), ctx.hook.id, raw, headers), 201)

    assert Repo.get!(Message, id).body == "**Resolved · Backup done**"
  end

  test "the hook's token works for an app that cannot sign", ctx do
    conn =
      alert(build_conn(), ctx.hook.id, %{"title" => "Hello", "source" => "datum"}, [
        {"authorization", "Bearer " <> ctx.token}
      ])

    assert %{"message_id" => id} = json_response(conn, 201)
    assert Repo.get!(Message, id).body == "**Note · Hello**\n\nfrom datum"
  end

  test "markup in an alert is escaped, never rendered", ctx do
    {raw, headers} =
      signed(ctx.secret, %{
        "title" => "<script>x</script> **bold**",
        "body" => "[click](javascript:x)"
      })

    assert %{"message_id" => id} =
             json_response(alert(build_conn(), ctx.hook.id, raw, headers), 201)

    message = Repo.get!(Message, id)
    refute message.body_html =~ "<script>"
    refute message.body_html =~ "<strong>bold</strong>"
    refute message.body_html =~ "href"
  end

  test "a replayed webhook-id is accepted once and posts once", ctx do
    {raw, headers} = signed(ctx.secret, @onq, id: "msg_same")
    assert json_response(alert(build_conn(), ctx.hook.id, raw, headers), 201)
    count = Repo.aggregate(from(m in Message, where: m.room_id == ^ctx.room.id), :count)

    assert %{"duplicate" => true} =
             json_response(alert(build_conn(), ctx.hook.id, raw, headers), 200)

    assert Repo.aggregate(from(m in Message, where: m.room_id == ^ctx.room.id), :count) == count
  end

  test "a bad signature, a stale one, a wrong token or an unknown hook is 401", ctx do
    {raw, headers} = signed(ctx.secret, @onq)
    tampered = String.replace(raw, "Deploy", "Deplay")

    assert %{"error" => %{"code" => "unauthorized"}} =
             json_response(alert(build_conn(), ctx.hook.id, tampered, headers), 401)

    {raw, headers} = signed(ctx.secret, @onq, ts: System.system_time(:second) - 3600)
    assert json_response(alert(build_conn(), ctx.hook.id, raw, headers), 401)

    {raw, headers} = signed(Signature.new_secret(), @onq)
    assert json_response(alert(build_conn(), ctx.hook.id, raw, headers), 401)

    {raw, headers} = signed(ctx.secret, @onq)
    assert json_response(alert(build_conn(), ctx.hook.id + 1000, raw, headers), 401)
    assert json_response(alert(build_conn(), "nope", raw, headers), 401)

    bad_token = [{"authorization", "Bearer tch_" <> String.duplicate("x", 43)}]
    assert json_response(alert(build_conn(), ctx.hook.id, @onq, bad_token), 401)
    assert json_response(alert(build_conn(), ctx.hook.id, @onq, []), 401)
  end

  test "an alert that is not one is 422 with a sentence", ctx do
    for {body, sentence} <- [
          {"not json", "Send a JSON object with at least a title."},
          {%{"body" => "no title"}, "Give a title."},
          {%{"title" => "x", "severity" => "panic"},
           "Use a severity of info, warning, critical or resolved."},
          {%{"title" => "x", "url" => "javascript:alert(1)"},
           "The url must be an http or https address."},
          {%{"title" => String.duplicate("x", 201)}, "Keep the title under 200 characters."}
        ] do
      {raw, headers} = signed(ctx.secret, body)

      assert %{"error" => %{"code" => "invalid", "message" => ^sentence}} =
               json_response(alert(build_conn(), ctx.hook.id, raw, headers), 422)
    end
  end

  test "a body over 64 KB is 413", ctx do
    {raw, headers} =
      signed(ctx.secret, %{"title" => "x", "body" => String.duplicate("y", 70_000)})

    assert json_response(alert(build_conn(), ctx.hook.id, raw, headers), 413)
  end

  test "only an active owner makes or removes an endpoint; removing revokes its agent", ctx do
    sam = member_fixture(%{name: "Sam"})

    assert {:error, :not_found} =
             RoomAlerts.add_hook(Scope.for_member(sam), %{
               "name" => "x",
               "room_id" => "#{ctx.room.id}"
             })

    assert {:error, :not_found} = RoomAlerts.remove_hook(Scope.for_member(sam), ctx.hook.id)
    assert :ok = RoomAlerts.remove_hook(ctx.scope, ctx.hook.id)
    assert Repo.get!(Techat.Accounts.Member, ctx.hook.agent_id).deactivated_at

    {raw, headers} = signed(ctx.secret, @onq)
    assert json_response(alert(build_conn(), ctx.hook.id, raw, headers), 401)
  end

  test "the agent made for an endpoint has no token of its own", ctx do
    assert {:ok, []} = Techat.Accounts.Agents.list_tokens(ctx.scope, ctx.hook.agent_id)
  end

  test "bearer scheme is accepted in any case", ctx do
    conn =
      alert(build_conn(), ctx.hook.id, %{"title" => "Lower"}, [
        {"authorization", "bearer " <> ctx.token}
      ])

    assert %{"message_id" => _} = json_response(conn, 201)

    conn2 =
      alert(build_conn(), ctx.hook.id, %{"title" => "Upper"}, [
        {"authorization", "BEARER " <> ctx.token}
      ])

    assert %{"message_id" => _} = json_response(conn2, 201)

    # RFC 7235 allows more than one space after the scheme.
    conn3 =
      alert(build_conn(), ctx.hook.id, %{"title" => "Spaced"}, [
        {"authorization", "Bearer  " <> ctx.token}
      ])

    assert %{"message_id" => _} = json_response(conn3, 201)
  end

  test "a webhook-id over 200 characters is refused with 422", ctx do
    long_id = "msg_" <> String.duplicate("a", 200)
    {raw, headers} = signed(ctx.secret, @onq, id: long_id)

    assert %{"error" => %{"code" => "invalid", "message" => msg}} =
             json_response(alert(build_conn(), ctx.hook.id, raw, headers), 422)

    assert msg =~ "200"
  end

  test "concurrent retries with the same webhook-id post once", ctx do
    {raw, headers} = signed(ctx.secret, @onq, id: "msg_concurrent_retry")

    results =
      1..4
      |> Enum.map(fn _ ->
        Task.async(fn -> alert(build_conn(), ctx.hook.id, raw, headers) end)
      end)
      |> Enum.map(&Task.await/1)

    statuses = Enum.map(results, & &1.status) |> Enum.sort()
    assert Enum.count(statuses, &(&1 == 201)) == 1
    assert Enum.count(statuses, &(&1 == 200)) == 3
    assert Repo.aggregate(from(m in Message, where: m.room_id == ^ctx.room.id), :count) == 1
  end

  test "a broken endpoint (creator left room or agent revoked) answers 409 with why", ctx do
    {:ok, _} = Techat.Chat.leave_room(ctx.scope, ctx.room.id)
    {raw, headers} = signed(ctx.secret, @onq)

    assert %{"error" => %{"code" => "endpoint_broken", "message" => msg}} =
             json_response(alert(build_conn(), ctx.hook.id, raw, headers), 409)

    assert msg =~ "no longer in the room"

    {:ok, _} = Techat.Accounts.Agents.revoke_agent(ctx.scope, ctx.hook.agent_id)
    {raw2, headers2} = signed(ctx.secret, @onq)

    assert %{"error" => %{"code" => "endpoint_broken", "message" => msg2}} =
             json_response(alert(build_conn(), ctx.hook.id, raw2, headers2), 409)

    assert msg2 =~ "revoked"
  end
end
