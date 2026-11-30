defmodule Techat.Push.Dispatch do
  @moduledoc """
  Sends notifications off the request path. Each event becomes one task
  under `Techat.Push.Tasks` (a `Task.Supervisor` with a cap on tasks at
  once; past it the event is dropped with a warning, never queued behind
  the action that caused it). The task applies the rules of the moment
  for each target, then sends to that person's devices a few at a time,
  each with a short time limit, and keeps the devices' records:

  - only an active person, never an agent and never whoever caused it;
  - only for a room they may read now (checked again here, not when the
    event happened);
  - not while they look at that room, or that thread, in a focused window
    (`TechatWeb.Presence.viewing?/3`);
  - only for a kind they have left on;
  - at most one push per conversation per person in 30 seconds
    (`Techat.Push.Throttle`).

  A 404 or 410 from the push service removes the device; any other failure
  counts against it (`Techat.Push.Subscriptions.failed/2`).
  """

  require Logger

  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}
  alias Techat.Chat.Access
  alias Techat.Push.{Keys, Payload, Sender, Subscriptions, Throttle}

  @sends_at_once 4
  @send_timeout_ms 15_000

  @doc """
  Runs `targets_fun` (which returns `Techat.Push.Notifications` targets) and
  sends to each target, in a task. `actor_id` is whoever caused it. Answers
  at once; does nothing while push is turned off in the config.
  """
  def start(actor_id, targets_fun) do
    if enabled?() do
      run(fn -> send_targets(actor_id, targets_fun.()) end)
    else
      :ok
    end
  end

  @doc "Sends a test notification to one device, in a task."
  def start_test(subscription) do
    run(fn ->
      result = deliver([subscription], Payload.test())
      [{subscription.member_id, result}]
    end)
  end

  defp run(fun) do
    report_to = Keyword.get(config(), :report_to)

    case Task.Supervisor.start_child(Techat.Push.Tasks, fn ->
           outcome = fun.()
           if report_to, do: send(report_to, {:push_done, outcome})
         end) do
      {:ok, _pid} ->
        :ok

      {:error, reason} ->
        Logger.warning(
          "A notification was not sent: too many are being sent (#{inspect(reason)})."
        )

        :ok
    end
  end

  defp send_targets(actor_id, targets) do
    for target <- targets, target.member_id != actor_id do
      {target.member_id, target.kind, send_target(target)}
    end
  end

  defp send_target(target) do
    member = Repo.get(Member, target.member_id)

    cond do
      not match?(%Member{kind: "person", deactivated_at: nil}, member) ->
        :inactive

      not Access.can_read?(Scope.for_member(member), target.room) ->
        :no_access

      TechatWeb.Presence.viewing?(member.id, target.room.id, target.thread_id) ->
        :viewing

      true ->
        settings = Subscriptions.settings_for(member.id)

        with true <- Map.fetch!(settings, target.kind) || :switched_off,
             [_ | _] = devices <- Subscriptions.for_member(member.id),
             {:send, count} <- Throttle.take(member.id, target.conversation) do
          deliver(devices, Payload.build(target, count, settings.show_text))
        else
          [] -> :no_devices
          :hold -> :held
          reason -> reason
        end
    end
  end

  # Sends to each device a few at a time and keeps its record. Returns
  # `{:sent, [status or error per device]}`.
  defp deliver(devices, payload) do
    keys = Keys.load!()
    subject = subject()

    results =
      devices
      |> Task.async_stream(
        fn device -> {device, Sender.deliver(device, payload, keys, subject)} end,
        max_concurrency: @sends_at_once,
        timeout: @send_timeout_ms,
        on_timeout: :kill_task,
        ordered: true
      )
      |> Enum.zip(devices)
      |> Enum.map(fn
        {{:ok, {device, result}}, _} -> record(device, result)
        {{:exit, _reason}, device} -> record(device, {:error, :timeout})
      end)

    {:sent, results}
  end

  defp record(device, {:ok, status}) when status in 200..299 do
    Subscriptions.sent(device)
    status
  end

  defp record(device, {:ok, status}) when status in [404, 410] do
    Subscriptions.gone(device)
    status
  end

  defp record(device, {:ok, status}) do
    Subscriptions.failed(device)
    status
  end

  defp record(device, {:error, reason}) do
    Subscriptions.failed(device)
    {:error, reason}
  end

  # Who the push services can reach about this install: its own address
  # when it has an https one, as it must for push to work at all.
  defp subject do
    case Keyword.get(config(), :subject) || TechatWeb.Endpoint.url() do
      "https://" <> _ = url -> url
      "mailto:" <> _ = address -> address
      _ -> "https://localhost"
    end
  end

  defp enabled?, do: Keyword.get(config(), :enabled, true)

  defp config, do: Application.get_env(:techat, Techat.Push, [])
end
