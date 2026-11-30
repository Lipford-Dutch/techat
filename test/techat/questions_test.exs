defmodule Techat.QuestionsTest do
  use Techat.DataCase

  alias Techat.{Chat, Questions}
  alias Techat.Accounts.{Agents, Scope}

  defp scope(member), do: Scope.for_member(member)

  setup do
    _owner = owner_fixture(%{name: "Olive"})
    sam = member_fixture(%{name: "Sam"})
    lee = member_fixture(%{name: "Lee"})
    {:ok, general} = Chat.get_room(scope(sam), "general")
    {agent, _} = agent_fixture(sam, %{name: "Claude", rooms: [general]})
    %{sam: sam, lee: lee, agent: agent, general: general}
  end

  defp ask(agent, room, attrs), do: Questions.ask(scope(agent), room, attrs)

  defp reply(member, room, question, body) do
    Chat.create_message(scope(member), room, %{
      "body" => body,
      "parent_id" => question.message_id
    })
  end

  test "the whole flow: ask, the person sees it waiting, replies, the agent reads the answer",
       %{sam: sam, agent: agent, general: g} do
    {:ok, q} = ask(agent, g, %{"body" => "Ship it?", "work_label" => "techat"})
    assert q.status == "waiting"
    assert q.asked_id == sam.id
    assert q.message.question.id == q.id
    assert q.message.work_label == "techat"

    assert Questions.count_waiting_on_me(scope(sam)) == 1
    assert {[%{id: id}], false} = Questions.list_waiting_on_me(scope(sam))
    assert id == q.id

    {:ok, _} = reply(sam, g, q, "Yes, ship it.")

    assert {:ok, answered} = Questions.get_question(scope(agent), q.id)
    assert answered.status == "answered"
    assert answered.answer.body == "Yes, ship it."
    assert answered.answer.author.id == sam.id
    assert answered.closed_at
    assert Questions.count_waiting_on_me(scope(sam)) == 0
  end

  test "names a person, who must be an active person in the room",
       %{sam: sam, lee: lee, agent: agent, general: g} do
    assert {:ok, %{asked_id: id}} = ask(agent, g, %{"body" => "Lee?", "to" => lee.id})
    assert id == lee.id
    assert {:ok, _} = ask(agent, g, %{"body" => "Lee?", "to" => Integer.to_string(lee.id)})

    private = room_fixture(sam, %{name: "Only Sam", kind: "private"})
    {:ok, _} = Agents.add_to_room(scope(sam), agent.id, private.id)
    assert {:error, :not_in_room} = ask(agent, private, %{"body" => "?", "to" => lee.id})
    assert {:error, :not_in_room} = ask(agent, g, %{"body" => "?", "to" => agent.id})
    assert {:error, :not_in_room} = ask(agent, g, %{"body" => "?", "to" => "nope"})
    assert {:error, :not_in_room} = ask(agent, g, %{"body" => "?", "to" => 999_999})
  end

  test "with nobody named it asks the owner, and refuses when the owner is not in the room",
       %{sam: sam, lee: lee, agent: agent} do
    room = room_fixture(lee, %{name: "Lee's room", kind: "open"})
    {:ok, _} = Chat.join_room(scope(sam), room.id)
    {:ok, _} = Agents.add_to_room(scope(sam), agent.id, room.id)
    assert {:ok, %{asked_id: id}} = ask(agent, room, %{"body" => "Owner?"})
    assert id == sam.id

    # The owner leaves (which takes the agent out); Lee adds nothing back, so
    # put the agent back by hand to test the owner rule alone.
    Repo.delete_all(
      from(m in Techat.Chat.Membership, where: m.room_id == ^room.id and m.member_id == ^sam.id)
    )

    assert {:error, :owner_not_in_room} = ask(agent, room, %{"body" => "Owner?"})
  end

  test "only an agent asks, and only where it may post", %{sam: sam, agent: agent} do
    assert {:error, :not_found} = Questions.ask(scope(sam), %Techat.Chat.Room{id: 1}, %{})
    other = room_fixture(sam, %{name: "Not added"})
    assert {:error, :not_found} = ask(agent, other, %{"body" => "?"})
  end

  test "a blank question is refused with a changeset and nothing is saved",
       %{sam: sam, agent: agent, general: g} do
    assert {:error, %Ecto.Changeset{}} = ask(agent, g, %{"body" => " "})
    assert Questions.count_waiting_on_me(scope(sam)) == 0
  end

  test "a reply from someone else does not answer it", %{lee: lee, agent: agent, general: g} do
    {:ok, q} = ask(agent, g, %{"body" => "Sam?"})
    {:ok, _} = reply(lee, g, q, "Not me")
    {:ok, _} = reply(agent, g, q, "Still waiting")
    assert {:ok, %{status: "waiting"}} = Questions.get_question(scope(agent), q.id)
  end

  test "only the first reply from the person asked is the answer",
       %{sam: sam, agent: agent, general: g} do
    {:ok, q} = ask(agent, g, %{"body" => "?"})
    {:ok, first} = reply(sam, g, q, "First")
    {:ok, _} = reply(sam, g, q, "Second")
    assert {:ok, %{answer_id: id}} = Questions.get_question(scope(agent), q.id)
    assert id == first.id
  end

  test "two replies from the person at once: one answers, it closes once",
       %{sam: sam, agent: agent, general: g} do
    {:ok, q} = ask(agent, g, %{"body" => "?"})
    Questions.subscribe_mine(scope(sam))
    Phoenix.PubSub.subscribe(Techat.PubSub, Questions.topic(q.id))

    results =
      1..2
      |> Enum.map(fn n -> Task.async(fn -> reply(sam, g, q, "Answer #{n}") end) end)
      |> Enum.map(&Task.await/1)

    assert Enum.all?(results, &match?({:ok, _}, &1))
    {:ok, answered} = Questions.get_question(scope(agent), q.id)
    assert answered.status == "answered"
    assert answered.answer_id in Enum.map(results, fn {:ok, m} -> m.id end)

    assert_receive {:question_closed, _}
    refute_receive {:question_closed, _}, 100
  end

  test "an agent withdraws only its own waiting question",
       %{sam: sam, agent: agent, general: g} do
    {other, _} = agent_fixture(sam, rooms: [g])
    {:ok, q} = ask(agent, g, %{"body" => "?"})

    assert {:error, :not_found} = Questions.withdraw(scope(other), q.id)
    assert {:error, :not_found} = Questions.withdraw(scope(sam), q.id)
    assert {:ok, %{status: "withdrawn"}} = Questions.withdraw(scope(agent), q.id)
    assert {:error, :closed} = Questions.withdraw(scope(agent), q.id)
    assert Questions.count_waiting_on_me(scope(sam)) == 0

    # A reply after it was withdrawn answers nothing.
    {:ok, _} = reply(sam, g, q, "Late")
    assert {:ok, %{status: "withdrawn"}} = Questions.get_question(scope(agent), q.id)
  end

  test "an agent reads only its own questions", %{sam: sam, agent: agent, general: g} do
    {other, _} = agent_fixture(sam, rooms: [g])
    {:ok, q} = ask(agent, g, %{"body" => "?"})

    assert {:error, :not_found} = Questions.get_question(scope(other), q.id)
    assert {:error, :not_found} = Questions.get_question(scope(sam), q.id)
    assert {:error, :not_found} = Questions.await_question(scope(other), q.id, 1)
    assert {:error, :not_found} = Questions.get_question(scope(agent), "x")
  end

  test "revoking the agent withdraws its waiting questions", %{sam: sam, agent: agent, general: g} do
    {:ok, _} = ask(agent, g, %{"body" => "?"})
    {:ok, _} = Agents.revoke_agent(scope(sam), agent.id)
    assert Questions.count_waiting_on_me(scope(sam)) == 0
  end

  describe "waiting for the answer" do
    test "returns as soon as the answer is saved", %{sam: sam, agent: agent, general: g} do
      {:ok, q} = ask(agent, g, %{"body" => "?"})

      waiter =
        Task.async(fn -> timed(fn -> Questions.await_question(scope(agent), q.id, 10) end) end)

      # The waiter is parked in `receive`, holding no database connection: the
      # reply below takes SQLite's write lock while it waits.
      Process.sleep(100)

      assert {:current_function, {Techat.Questions, :wait_closed, 2}} =
               Process.info(waiter.pid, :current_function)

      {:ok, _} = reply(sam, g, q, "Yes")
      {ms, {:ok, answered}} = Task.await(waiter)
      assert answered.status == "answered"
      assert answered.answer.body == "Yes"
      assert ms < 2_000
    end

    test "returns waiting at the limit", %{agent: agent, general: g} do
      {:ok, q} = ask(agent, g, %{"body" => "?"})
      {ms, {:ok, still}} = timed(fn -> Questions.await_question(scope(agent), q.id, 1) end)
      assert still.status == "waiting"
      assert ms >= 1_000 and ms < 3_000
    end

    test "a closed question returns at once", %{sam: sam, agent: agent, general: g} do
      {:ok, q} = ask(agent, g, %{"body" => "?"})
      {:ok, _} = reply(sam, g, q, "Yes")

      {ms, {:ok, %{status: "answered"}}} =
        timed(fn -> Questions.await_question(scope(agent), q.id, 10) end)

      assert ms < 500
    end
  end

  test "a question for someone with the room open is waiting on them at once",
       %{sam: sam, agent: agent, general: g} do
    Questions.subscribe_mine(scope(sam))
    :ok = Chat.subscribe_room(scope(sam), g)
    {:ok, q} = ask(agent, g, %{"body" => "Now?"})

    assert_receive :questions_changed
    assert_receive {:message_created, %{id: id, question: %{status: "waiting", asked_id: asked}}}
    assert id == q.message_id
    assert asked == sam.id
  end

  test "people's posts never carry a work label; an agent's label follows the name rule",
       %{sam: sam, agent: agent, general: g} do
    {:ok, m} = Chat.create_message(scope(sam), g, %{"body" => "Hi", "work_label" => "nope"})
    assert m.work_label == nil

    {:ok, m} = Chat.create_message(scope(agent), g, %{"body" => "Hi", "work_label" => " repo "})
    assert m.work_label == "repo"

    {:ok, m} = Chat.create_message(scope(agent), g, %{"body" => "Hi", "work_label" => ""})
    assert m.work_label == nil

    assert {:error, cs} =
             Chat.create_message(scope(agent), g, %{
               "body" => "Hi",
               "work_label" => String.duplicate("x", 41)
             })

    assert "Use 40 characters or fewer." in errors_on(cs).work_label

    assert {:error, cs} =
             Chat.create_message(scope(agent), g, %{"body" => "Hi", "work_label" => "a\nb"})

    assert errors_on(cs).work_label != []

    assert {:error, cs} =
             Chat.create_message(scope(agent), g, %{"body" => "Hi", "work_label" => 12})

    assert "Use text for the work label." in errors_on(cs).work_label
  end

  defp timed(fun) do
    start = System.monotonic_time(:millisecond)
    result = fun.()
    {System.monotonic_time(:millisecond) - start, result}
  end
end
