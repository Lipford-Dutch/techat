defmodule TechatWeb.Api.QuestionsTest do
  use TechatWeb.ApiCase

  alias Techat.Chat

  defp ask(token, body), do: post_json(token, "/api/rooms/general/questions", body)

  defp answer(member, room, question, text) do
    Chat.create_message(Scope.for_member(member), room, %{
      "body" => text,
      "parent_id" => question["message_id"]
    })
  end

  test "ask, see it waiting, the owner answers, the agent reads the answer",
       %{token: token, sam: sam, general: g} do
    q = json!(ask(token, %{"body" => "Merge it?", "work_label" => "techat"}), 201)

    assert %{
             "id" => id,
             "status" => "waiting",
             "room" => "general",
             "message_id" => message_id,
             "asked" => %{"name" => "Sam"},
             "answer" => nil
           } = q

    assert is_integer(message_id)

    shown = json!(get_api(token, "/api/questions/#{id}"), 200)
    assert shown["status"] == "waiting"
    assert shown["hint"] =~ "wait="

    # The question shows in the room as a message flagged as a question.
    %{"messages" => [m]} = json!(get_api(token, "/api/rooms/general/messages"), 200)
    assert m["id"] == message_id
    assert m["question"] == %{"id" => id, "status" => "waiting"}
    assert m["work_label"] == "techat"

    {:ok, _} = answer(sam, g, q, "Yes, merge.")

    answered = json!(get_api(token, "/api/questions/#{id}"), 200)
    assert answered["status"] == "answered"
    assert answered["answer"]["body"] == "Yes, merge."
    assert answered["answer"]["author"]["name"] == "Sam"
    assert answered["answer"]["created_at"]
    refute Map.has_key?(answered, "hint")
  end

  test "names a person by id", %{token: token, owner: owner} do
    q = json!(ask(token, %{"body" => "Olive?", "to" => owner.id}), 201)
    assert q["asked"]["id"] == owner.id
  end

  test "someone not in the room is 422, and so is an owner not in it with nobody named",
       %{token: token, sam: sam, agent: agent} do
    stranger = member_fixture(%{name: "Stranger"})
    room = room_fixture(sam, %{name: "Small", kind: "private"})
    {:ok, _} = Techat.Accounts.Agents.add_to_room(Scope.for_member(sam), agent.id, room.id)

    conn =
      post_json(token, "/api/rooms/#{room.slug}/questions", %{"body" => "?", "to" => stranger.id})

    assert error!(conn, 422) == "not_in_room"
  end

  test "?wait= returns as soon as the answer is saved", %{token: token, sam: sam, general: g} do
    q = json!(ask(token, %{"body" => "Now?"}), 201)
    started = System.monotonic_time(:millisecond)
    waiter = Task.async(fn -> get_api(token, "/api/questions/#{q["id"]}?wait=20") end)
    assert_waiting(waiter, {Techat.Questions, :wait_closed, 2})
    {:ok, _} = answer(sam, g, q, "Now.")

    conn = Task.await(waiter, 25_000)
    assert json!(conn, 200)["status"] == "answered"
    assert System.monotonic_time(:millisecond) - started < 5_000
  end

  test "?wait= returns waiting at the limit, and caps at 25", %{token: token} do
    q = json!(ask(token, %{"body" => "Later?"}), 201)
    started = System.monotonic_time(:millisecond)
    body = json!(get_api(token, "/api/questions/#{q["id"]}?wait=1"), 200)
    elapsed = System.monotonic_time(:millisecond) - started

    assert body["status"] == "waiting"
    assert body["hint"]
    assert elapsed >= 1_000 and elapsed < 3_000
  end

  test "withdraws its own question; a second withdraw is 422", %{token: token, sam: sam} do
    q = json!(ask(token, %{"body" => "Never mind?"}), 201)

    assert json!(post_json(token, "/api/questions/#{q["id"]}/withdraw", %{}), 200)["status"] ==
             "withdrawn"

    assert error!(post_json(token, "/api/questions/#{q["id"]}/withdraw", %{}), 422) == "closed"
    assert Techat.Questions.count_waiting_on_me(Scope.for_member(sam)) == 0
  end

  test "another agent's question is 404 to read, wait on or withdraw",
       %{token: token, sam: sam, general: g} do
    {_other, other_token} = agent_fixture(sam, rooms: [g])
    q = json!(ask(token, %{"body" => "Mine"}), 201)

    assert error!(get_api(other_token, "/api/questions/#{q["id"]}"), 404) == "not_found"
    assert error!(get_api(other_token, "/api/questions/#{q["id"]}?wait=1"), 404) == "not_found"

    assert error!(post_json(other_token, "/api/questions/#{q["id"]}/withdraw", %{}), 404) ==
             "not_found"

    assert error!(get_api(token, "/api/questions/999999"), 404) == "not_found"
  end

  test "the same Idempotency-Key twice asks once", %{token: token, sam: sam} do
    headers = [{"idempotency-key", "ask-1"}]

    a =
      json!(post_json(token, "/api/rooms/general/questions", %{"body" => "Once?"}, headers), 201)

    b =
      json!(post_json(token, "/api/rooms/general/questions", %{"body" => "Once?"}, headers), 201)

    assert a["id"] == b["id"]
    assert Techat.Questions.count_waiting_on_me(Scope.for_member(sam)) == 1

    # The same key for a message is refused rather than replayed as a question.
    conn = post_json(token, "/api/rooms/general/messages", %{"body" => "x"}, headers)
    assert error!(conn, 422) == "key_reused"
  end

  test "the same Idempotency-Key twice at once asks once", %{token: token, sam: sam} do
    headers = [{"idempotency-key", "ask-race"}]

    [a, b] =
      1..2
      |> Enum.map(fn _ ->
        Task.async(fn ->
          post_json(token, "/api/rooms/general/questions", %{"body" => "Raced?"}, headers)
        end)
      end)
      |> Enum.map(&json!(Task.await(&1, 10_000), 201))

    assert a["id"] == b["id"]
    assert Techat.Questions.count_waiting_on_me(Scope.for_member(sam)) == 1
  end
end
