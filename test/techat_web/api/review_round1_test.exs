defmodule TechatWeb.Api.ReviewRound1Test do
  @moduledoc "API edge cases found in review: ids past 2^63, stuck idempotency claims, HTML errors, rate keys, marks, removed answers, token spellings."
  use TechatWeb.ApiCase

  alias Techat.{Chat, Idempotency, Questions}
  alias Techat.Accounts.Agents

  describe "ids past the 64-bit limit" do
    test "parse_id takes 1 to 2^63 - 1, as an integer or as text" do
      max = 9_223_372_036_854_775_807
      assert {:ok, ^max} = Techat.Accounts.parse_id(max)
      assert {:ok, ^max} = Techat.Accounts.parse_id(Integer.to_string(max))
      assert {:error, :not_found} = Techat.Accounts.parse_id(max + 1)
      assert {:error, :not_found} = Techat.Accounts.parse_id(Integer.to_string(max + 1))
      assert {:error, :not_found} = Techat.Accounts.parse_id(Integer.pow(10, 23))
    end

    test "thread and to at 2^63 and 10^23 are a JSON 404 or 422, never a 500", %{token: token} do
      for big <- [Integer.pow(2, 63), Integer.pow(10, 23)] do
        for value <- [big, Integer.to_string(big)] do
          conn =
            post_json(token, "/api/rooms/general/messages", %{"body" => "x", "thread" => value})

          assert error!(conn, 404) == "not_found"
          conn = post_json(token, "/api/rooms/general/questions", %{"body" => "x", "to" => value})
          assert error!(conn, 422) == "not_in_room"
        end

        for path <- ["/api/messages/#{big}/thread", "/api/questions/#{big}"] do
          assert error!(get_api(token, path), 404) == "not_found"
        end
      end
    end
  end

  describe "Idempotency-Key claims" do
    test "a request that raises frees its key at once", %{agent: agent} do
      scope = Scope.for_member(agent)

      assert_raise RuntimeError, fn ->
        Idempotency.run(scope, "boom", "message", fn -> raise "crash" end)
      end

      started = System.monotonic_time(:millisecond)

      assert {:ok, %{id: 7}} =
               Idempotency.run(scope, "boom", "message", fn -> {:ok, %{id: 7}} end)

      assert System.monotonic_time(:millisecond) - started < 1_000
    end

    test "a request that exits frees its key", %{agent: agent} do
      scope = Scope.for_member(agent)
      catch_exit(Idempotency.run(scope, "gone", "message", fn -> exit(:boom) end))

      assert {:ok, %{id: 8}} =
               Idempotency.run(scope, "gone", "message", fn -> {:ok, %{id: 8}} end)
    end

    test "a claim with no result older than 30 seconds is taken over", %{agent: agent} do
      old = DateTime.add(DateTime.utc_now(:second), -31, :second)

      Techat.Repo.insert_all("idempotency_keys", [
        %{
          agent_id: agent.id,
          key_hash: :crypto.hash(:sha256, "stale"),
          kind: "message",
          inserted_at: old
        }
      ])

      started = System.monotonic_time(:millisecond)

      assert {:ok, %{id: 9}} =
               Idempotency.run(Scope.for_member(agent), "stale", "message", fn ->
                 {:ok, %{id: 9}}
               end)

      assert System.monotonic_time(:millisecond) - started < 1_000
    end
  end

  describe "every /api error is JSON" do
    test "invalid UTF-8 and a malformed escape in the query", %{token: token} do
      for q <- ["q=%C3%28", "limit=%C3%28", "%FF=1", "x=%E0%A4%A"] do
        conn = get_api(token, "/api/rooms?" <> q)
        assert error!(conn, 400) == "bad_request"
      end

      # Without a token: JSON too, and the token is answered first (M8 review).
      assert error!(get_api(nil, "/api/rooms?q=%C3%28"), 401) == "unauthorized"
      assert error!(get_api(token, "/api/rooms/%FF/messages"), 400) == "bad_request"
    end

    test "an exception inside a controller is a JSON 500 with no detail", %{token: token} do
      Techat.Repo.query!("DROP TABLE questions")

      {status, headers, body} =
        assert_error_sent(500, fn -> get_api(token, "/api/questions/1") end)

      assert status == 500
      assert Enum.any?(headers, fn {k, v} -> k == "content-type" and v =~ "application/json" end)

      assert Jason.decode!(body) == %{
               "error" => %{"code" => "server_error", "message" => "Internal Server Error"}
             }
    end
  end

  test "a new token does not give the agent a fresh minute", %{
    sam: sam,
    agent: agent,
    token: token
  } do
    old = Application.get_env(:techat, Techat.Accounts.AgentLimiter, [])
    Application.put_env(:techat, Techat.Accounts.AgentLimiter, reads_per_minute: 2)
    on_exit(fn -> Application.put_env(:techat, Techat.Accounts.AgentLimiter, old) end)

    assert json!(get_api(token, "/api/rooms"), 200)
    assert json!(get_api(token, "/api/rooms"), 200)
    assert error!(get_api(token, "/api/rooms"), 429) == "rate_limited"

    {:ok, new} = Agents.new_token(Scope.for_member(sam), agent.id)
    assert error!(get_api(new, "/api/rooms"), 429) == "rate_limited"
  end

  test "private-use mention marks are never stored or returned", %{token: token} do
    body = "a" <> "0b @Sam"
    posted = json!(post_json(token, "/api/rooms/general/messages", %{"body" => body}), 201)
    assert posted["body"] == "a0b @Sam"
    refute posted["body"] =~ ~r/[\x{E000}\x{E001}]/u

    assert error!(post_json(token, "/api/rooms/general/messages", %{"body" => ""}), 422) ==
             "invalid_body"
  end

  test "an answer removed later: still answered, the body null and deleted true",
       %{token: token, sam: sam, general: g} do
    q = json!(post_json(token, "/api/rooms/general/questions", %{"body" => "?"}), 201)

    {:ok, reply} =
      Chat.create_message(Scope.for_member(sam), g, %{
        "body" => "Yes",
        "parent_id" => q["message_id"]
      })

    {:ok, _} = Chat.delete_message(Scope.for_member(sam), reply.id)

    shown = json!(get_api(token, "/api/questions/#{q["id"]}"), 200)
    assert shown["status"] == "answered"
    assert shown["answer"]["deleted"] == true
    assert shown["answer"]["body"] == nil
  end

  test "a withdrawn question says why", %{token: token, sam: sam, agent: agent, general: g} do
    q = json!(post_json(token, "/api/rooms/general/questions", %{"body" => "?"}), 201)
    {:ok, _} = Agents.remove_from_room(Scope.for_member(sam), agent.id, g.id)
    _ = Questions
    # The agent can no longer read the room, but still learns how its question ended.
    shown = json!(get_api(token, "/api/questions/#{q["id"]}"), 200)
    assert {shown["status"], shown["withdrawn_reason"]} == {"withdrawn", "agent_removed"}
    assert shown["room_available"] == false
  end

  test "a token is accepted in its one spelling only", %{token: token} do
    "tca_" <> encoded = token
    {head, last} = String.split_at(encoded, -1)

    alphabet =
      String.graphemes("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")

    # Characters whose leftover bits differ decode to the same bytes; only
    # the token as shown is accepted.
    same =
      for c <- alphabet,
          c != last,
          Base.url_decode64(head <> c, padding: false) ==
            Base.url_decode64(encoded, padding: false),
          do: "tca_" <> head <> c

    assert same != []

    for other <- same do
      assert Agents.authenticate(other) == :error
      assert error!(get_api(other, "/api/rooms"), 401) == "unauthorized"
    end

    assert {:ok, _} = Agents.authenticate(token)
  end
end
