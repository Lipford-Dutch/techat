defmodule Techat.Push.Dispatch do
  @moduledoc """
  Decides who an event notifies, off the request path. The chat hands each
  event over with `start/2`, which only sends a message to this process and
  returns; this process works through events one at a time, so a burst
  queues here instead of taking sending slots, and an event with no one to
  notify is never handed over at all (`Techat.Push`). For each target it
  applies the rules of the moment:

  - only an active person, never an agent and never whoever caused it;
  - only for a room they may read now (checked again here, not when the
    event happened);
  - not while they look at that room, or that thread, in a focused window
    (`TechatWeb.Presence.viewing?/3`);
  - only at the room's notification level, except that a question waiting
    on them and the result of work they asked for come through at every
    level;
  - only for a kind they have left on, except that on Every message each
    message in the room's list comes through whatever the switches say
    (the room's level is the choice), and only with a device;
  - at most one push per conversation per person in 30 seconds
    (`Techat.Push.Throttle`).

  Nothing is sent while outbound deliveries are paused
  (`Techat.Instance.outbound_paused?/0`, which a restore turns on): a
  restored or staging copy has the same keys and devices as the original,
  and would otherwise notify real phones.

  What passes is queued for sending in `Techat.Push.Outbox`, which sends to
  each person in turn. Past 10,000 events waiting here, a new one is
  dropped and counted there.

  A GenServer because events must be taken one at a time; it holds no state.
  """
  use GenServer
  require Logger

  import Ecto.Query, only: [from: 2]

  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}
  alias Techat.Chat.Access
  alias Techat.Push.{Outbox, Payload, Subscriptions, Throttle}

  @max_waiting_events 10_000

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc """
  Hands over an event: `targets_fun` returns its `Techat.Push.Notifications`
  targets and runs in this process; `actor_id` is whoever caused it.
  Returns at once. Does nothing while push is turned off in the config.
  """
  def start(actor_id, targets_fun) do
    cond do
      not enabled?() ->
        :ok

      waiting() >= @max_waiting_events ->
        Outbox.dropped(1)

      true ->
        GenServer.cast(__MODULE__, {:event, actor_id, targets_fun})
    end
  end

  @doc "An event with no one to notify: nothing to do, said to a test that listens."
  def nothing do
    if enabled?(), do: report([])
    :ok
  end

  @doc """
  Queues a test notification for one device, past every rule but the
  pause: `{:error, :paused}` while outbound deliveries are paused.
  """
  def start_test(subscription) do
    if Techat.Instance.outbound_paused?(),
      do: {:error, :paused},
      else: queue_test(subscription)
  end

  defp queue_test(subscription) do
    conversation = {:test, subscription.id}

    Outbox.enqueue(subscription.member_id, %{
      conversation: conversation,
      count: 1,
      payload: Payload.test(),
      device_id: subscription.id
    })

    report([{subscription.member_id, :test, {:queued, conversation}}])
    :ok
  end

  defp waiting do
    case Process.whereis(__MODULE__) do
      nil -> 0
      pid -> pid |> Process.info(:message_queue_len) |> elem(1)
    end
  end

  @impl true
  def init(nil), do: {:ok, nil}

  # One event's failure (a database error, a bug) is logged and the next
  # event goes on; this process does not restart for it.
  @impl true
  def handle_cast({:event, actor_id, targets_fun}, state) do
    outcome =
      try do
        paused? = Techat.Instance.outbound_paused?()

        for target <- targets_fun.(), target.member_id != actor_id do
          {target.member_id, target.kind, if(paused?, do: :paused, else: decide(target))}
        end
      rescue
        error ->
          Logger.error("Notifications for an event failed: " <> Exception.message(error))
          []
      end

    report(outcome)
    {:noreply, state}
  end

  defp decide(target) do
    member = Repo.get(Member, target.member_id)

    with :ok <- reader(member, target),
         :ok <- not_viewing(member, target) do
      settings = Subscriptions.settings_for(member.id)

      with :ok <- wanted(settings, target),
           true <- Subscriptions.any?(member.id) || :no_devices,
           {:send, count} <- Throttle.take(member.id, target.conversation) do
        Outbox.enqueue(member.id, %{
          conversation: target.conversation,
          count: count,
          target: target,
          show_text: settings.show_text
        })

        {:queued, target.conversation}
      else
        :hold -> :held
        reason -> reason
      end
    end
  end

  defp not_viewing(member, target) do
    if TechatWeb.Presence.viewing?(member.id, target.room.id, target.thread_id),
      do: :viewing,
      else: :ok
  end

  @doc """
  The first rules, whatever carries the notification: `:ok` for an active
  person who may read the target's room now, otherwise `:inactive` or
  `:no_access`. `member` is the target's member as loaded (nil when gone).
  """
  def reader(member, target) do
    cond do
      not match?(%Member{kind: "person", deactivated_at: nil}, member) -> :inactive
      not Access.can_read?(Scope.for_member(member), target.room) -> :no_access
      true -> :ok
    end
  end

  @doc """
  The person's own choices, whatever carries the notification: `:ok` when
  the room's notification level and the kind's switch in `settings`
  (`Techat.Push.Subscriptions.settings_for/1`) let the target through,
  otherwise `:switched_off`. Web Push (`decide/1` here) and the desktop
  app's feed (`Techat.Push.DesktopFeed`) both ask this, so the two never
  disagree.
  """
  def wanted(settings, target) do
    level = level_of(target)

    if room_enabled?(target, level) and kind_enabled?(settings, target, level),
      do: :ok,
      else: :switched_off
  end

  # Tests name a process to be told what each event came to.
  defp report(outcome) do
    if pid = Keyword.get(config(), :report_to), do: send(pid, {:push_done, outcome})
  end

  defp enabled?, do: Keyword.get(config(), :enabled, true)

  defp config, do: Application.get_env(:techat, Techat.Push, [])

  # The member's level in the target's room as it is now; nil when they
  # are not in it.
  defp level_of(target) do
    Repo.one(
      from(m in Techat.Chat.Membership,
        where: m.room_id == ^target.room.id and m.member_id == ^target.member_id,
        select: m.notification_level
      )
    )
  end

  # On Every message the room's level is the choice: each message in its
  # list comes through, a mention or a question too, whatever the switches.
  defp kind_enabled?(_settings, %{kind: :everything}, _level), do: true
  defp kind_enabled?(_settings, %{in_list?: true}, "everything"), do: true
  defp kind_enabled?(settings, target, _level), do: Map.fetch!(settings, target.kind)

  # A question waiting on the person, and the result of work they asked
  # for, come through at every level: those are what a person is needed for.
  defp room_enabled?(%{kind: :questions}, _level), do: true
  defp room_enabled?(%{kind: :work, asked?: true}, _level), do: true

  defp room_enabled?(target, level) do
    case level do
      "muted" ->
        false

      "mentions" ->
        target.kind in [:questions, :mentions] or Map.get(target, :mentioned?, false)

      # Every message is only for those still on that level when it is sent.
      "everything" ->
        true

      nil ->
        target.kind != :everything

      _level ->
        target.kind != :everything
    end
  end
end
