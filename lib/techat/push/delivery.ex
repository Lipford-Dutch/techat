defmodule Techat.Push.Delivery do
  @moduledoc """
  One person's send, run by `Techat.Push.Outbox` in a task: each job (one
  conversation's notification) to each of the person's devices, a few
  devices at a time, each with a time limit, and the devices' records kept.

  Each device is on its own: whatever goes wrong with one (a refusal, a
  timeout, a crash in the client, keys that cannot be used) is recorded for
  that device alone and the others still get the push.

  - 2xx: sent; the device's failures and any hold are cleared.
  - 404 or 410, or keys that cannot be used: the device is removed.
  - A timeout: a failure, and the device is put on hold (`Techat.Push.Holds`).
  - Anything else: a failure (`Techat.Push.Subscriptions.failed/2`, removed
    after a week of them).
  """
  require Logger

  alias Techat.Push.{Holds, Keys, Payload, Sender, Subscriptions}

  @devices_at_once 4
  @send_timeout_ms 15_000

  @doc "Sends `jobs` to the member's devices."
  def run(member_id, jobs) do
    keys = Keys.load!()
    subject = subject()
    devices = Subscriptions.for_member(member_id)
    badge = if devices != [], do: unread_total(member_id)

    for job <- jobs do
      devices =
        if job[:device_id], do: Enum.filter(devices, &(&1.id == job.device_id)), else: devices

      payload = job[:payload] || Payload.build(job.target, job.count, job.show_text, badge)
      results = deliver(devices, payload, keys, subject)
      report({:push_sent, member_id, job.conversation, results})
    end

    :ok
  end

  @doc """
  The member's unread total, as the sidebar counts it, for the app's
  badge; nil when it cannot be had, and the badge is then left alone.
  """
  def unread_total(member_id) do
    case Techat.Repo.get(Techat.Accounts.Member, member_id) do
      %Techat.Accounts.Member{} = member ->
        member
        |> Techat.Accounts.Scope.for_member()
        |> Techat.Chat.unread_counts()
        |> Map.values()
        |> Enum.sum_by(& &1.messages)

      nil ->
        nil
    end
  rescue
    error ->
      Logger.warning("The unread total for a push failed: " <> Exception.message(error))
      nil
  end

  defp deliver(devices, payload, keys, subject) do
    {held, ready} = Enum.split_with(devices, &Holds.held?(&1.id))

    sent =
      ready
      |> Task.async_stream(&send_one(&1, payload, keys, subject),
        max_concurrency: @devices_at_once,
        timeout: limit(:send_timeout_ms, @send_timeout_ms),
        on_timeout: :kill_task,
        ordered: true
      )
      |> Enum.zip(ready)
      |> Enum.map(fn
        {{:ok, result}, device} -> record(device, result)
        {{:exit, _reason}, device} -> record(device, {:error, :timeout})
      end)

    sent ++ Enum.map(held, fn _ -> :on_hold end)
  end

  # Runs in its own task; nothing it meets may end the person's send.
  defp send_one(device, payload, keys, subject) do
    Sender.deliver(device, payload, keys, subject)
  rescue
    error ->
      Logger.warning("A push to a device failed: " <> Exception.message(error))
      {:error, :crashed}
  catch
    kind, _reason ->
      Logger.warning("A push to a device failed (#{kind}).")
      {:error, :crashed}
  end

  defp record(device, {:ok, status}) when status in 200..299 do
    Subscriptions.sent(device)
    Holds.clear(device.id)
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

  defp record(device, {:error, :invalid_keys}) do
    Subscriptions.gone(device)
    {:error, :invalid_keys}
  end

  defp record(device, {:error, :timeout}) do
    Subscriptions.failed(device)
    Holds.hold(device.id)
    {:error, :timeout}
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

  defp report(message) do
    if pid = Keyword.get(config(), :report_to), do: send(pid, message)
  end

  defp limit(key, default), do: Keyword.get(config(), key, default)

  defp config, do: Application.get_env(:techat, Techat.Push, [])
end
