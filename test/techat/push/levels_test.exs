defmodule Techat.Push.LevelsTest do
  @moduledoc """
  A room's notification level as one table: for each level and each kind of
  event, whether Lee gets a push (and of which kind) and whether the room
  counts it as unread for Lee. Sam, or Sam's agent, causes every event.
  """
  use Techat.DataCase

  alias Techat.{Chat, FakePush, Questions}
  alias Techat.Accounts.Scope
  alias Techat.Push.Throttle

  defp scope(member), do: Scope.for_member(member)

  setup do
    previous = Application.get_env(:techat, Techat.Push)

    Application.put_env(:techat, Techat.Push,
      enabled: true,
      allow_loopback: true,
      report_to: self()
    )

    on_exit(fn -> Application.put_env(:techat, Techat.Push, previous) end)
    Throttle.reset()
    Techat.Push.Holds.reset()

    _owner = owner_fixture(%{name: "Olive"})
    sam = member_fixture(%{name: "Sam"})
    lee = member_fixture(%{name: "Lee"})
    {:ok, general} = Chat.get_room(scope(sam), "general")
    push = FakePush.start()
    FakePush.subscribe(push, lee)
    {agent, _token} = agent_fixture(sam, %{name: "Claude", rooms: [general]})
    %{sam: sam, lee: lee, agent: agent, general: general}
  end

  # What one event came to for Lee: `{kind, :sent}`, `{kind, reason}`, or
  # nil when Lee was no target at all.
  defp lee_outcome(lee) do
    assert_receive {:push_done, outcome}, 5_000

    case List.keyfind(outcome, lee.id, 0) do
      {_, kind, {:queued, conversation}} ->
        lee_id = lee.id
        assert_receive {:push_sent, ^lee_id, ^conversation, [201]}, 5_000
        {kind, :sent}

      {_, kind, reason} ->
        {kind, reason}

      nil ->
        nil
    end
  end

  defp unread(lee, room) do
    get_in(Chat.unread_counts(scope(lee)), [room.id, :messages]) || 0
  end

  defp post(member, room, attrs) do
    {:ok, message} = Chat.create_message(scope(member), room, attrs)
    message
  end

  # Each event, run after Lee's level is set and the room is read.
  defp event(:message, %{sam: sam, general: general}),
    do: post(sam, general, %{"body" => "The build is green."})

  defp event(:mention, %{sam: sam, general: general}),
    do: post(sam, general, %{"body" => "@Lee the build is green."})

  defp event(:asked, %{agent: agent, lee: lee, general: general}) do
    {:ok, _} = Questions.ask(scope(agent), general, %{"body" => "Ship it?", "to" => lee.id})
  end

  defp event(:asked_someone_else, %{agent: agent, general: general}) do
    {:ok, _} = Questions.ask(scope(agent), general, %{"body" => "Ship it?"})
  end

  defp event(:reply_in_thread, %{sam: sam, general: general, parent: parent}),
    do: post(sam, general, %{"body" => "A detail.", "parent_id" => parent.id})

  defp event(:mention_in_thread, %{sam: sam, general: general, parent: parent}),
    do: post(sam, general, %{"body" => "@Lee a detail.", "parent_id" => parent.id})

  # level, event, Lee's push, unread in the room for Lee.
  @table [
    {"everything", :message, {:everything, :sent}, 1},
    {"everything", :mention, {:mentions, :sent}, 1},
    {"everything", :asked, {:questions, :sent}, 1},
    {"everything", :asked_someone_else, {:everything, :sent}, 1},
    {"everything", :reply_in_thread, nil, 0},
    {"everything", :mention_in_thread, {:mentions, :sent}, 1},
    {"all", :message, nil, 1},
    {"all", :mention, {:mentions, :sent}, 1},
    {"all", :asked, {:questions, :sent}, 1},
    {"all", :asked_someone_else, nil, 1},
    {"all", :reply_in_thread, nil, 0},
    {"all", :mention_in_thread, {:mentions, :sent}, 1},
    {"mentions", :message, nil, 0},
    {"mentions", :mention, {:mentions, :sent}, 1},
    {"mentions", :asked, {:questions, :sent}, 0},
    {"mentions", :asked_someone_else, nil, 0},
    {"mentions", :reply_in_thread, nil, 0},
    {"mentions", :mention_in_thread, {:mentions, :sent}, 1},
    {"muted", :message, nil, 0},
    {"muted", :mention, {:mentions, :switched_off}, 0},
    {"muted", :asked, {:questions, :sent}, 0},
    {"muted", :asked_someone_else, nil, 0},
    {"muted", :reply_in_thread, nil, 0},
    {"muted", :mention_in_thread, {:mentions, :switched_off}, 0}
  ]

  for {level, kind, push, unread} <- @table do
    @level level
    @kind kind
    @push push
    @unread unread

    test "#{level}: #{kind} → push #{inspect(push)}, #{unread} unread", context do
      %{lee: lee, sam: sam, general: general} = context
      parent = post(sam, general, %{"body" => "The plan"})
      _ = lee_outcome(lee)
      :ok = Chat.mark_read(scope(lee), general, parent.id)
      {:ok, _} = Chat.set_notification_level(scope(lee), general, @level)

      event(@kind, Map.put(context, :parent, parent))

      assert lee_outcome(lee) == @push
      assert unread(lee, general) == @unread
    end
  end

  # level, event, the kind's switch turned off on the Notifications page,
  # Lee's push. On Every message the room's level wins over the switches
  # for a message in the room's list; elsewhere the switch holds.
  @switched_off [
    {"everything", :mention, "mentions", {:mentions, :sent}},
    {"everything", :asked, "questions", {:questions, :sent}},
    {"everything", :mention_in_thread, "mentions", {:mentions, :switched_off}},
    {"all", :mention, "mentions", {:mentions, :switched_off}},
    {"all", :asked, "questions", {:questions, :switched_off}}
  ]

  for {level, kind, switch, push} <- @switched_off do
    @level level
    @kind kind
    @switch switch
    @push push

    test "#{level}: #{kind} with #{switch} switched off → push #{inspect(push)}", context do
      %{lee: lee, sam: sam, general: general} = context
      parent = post(sam, general, %{"body" => "The plan"})
      _ = lee_outcome(lee)
      {:ok, _} = Techat.Push.update_settings(scope(lee), %{@switch => "false"})
      {:ok, _} = Chat.set_notification_level(scope(lee), general, @level)

      event(@kind, Map.put(context, :parent, parent))

      assert lee_outcome(lee) == @push
    end
  end

  test "every message stops once the level changes back before it is sent",
       %{sam: sam, lee: lee, general: general} do
    {:ok, _} = Chat.set_notification_level(scope(lee), general, "everything")
    post(sam, general, %{"body" => "One"})
    assert lee_outcome(lee) == {:everything, :sent}
    {:ok, _} = Chat.set_notification_level(scope(lee), general, "all")
    post(sam, general, %{"body" => "Two"})
    assert_receive {:push_done, []}, 5_000
  end

  test "every message never notifies its author", %{lee: lee, general: general} do
    {:ok, _} = Chat.set_notification_level(scope(lee), general, "everything")
    post(lee, general, %{"body" => "Mine"})
    assert_receive {:push_done, []}, 5_000
  end

  test "a direct message has no every message level", %{sam: sam, lee: lee} do
    {:ok, dm} = Chat.start_direct(scope(sam), [lee.id])

    assert {:error, :not_allowed} = Chat.set_notification_level(scope(lee), dm, "everything")
    assert {:ok, _} = Chat.set_notification_level(scope(lee), dm, "mentions")
  end
end
