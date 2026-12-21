defmodule Techat.Work.Timeouts do
  @moduledoc """
  The contract's time limits, applied by `sweep/1`: a queued request that
  no connector takes within `queue_timeout_hours/0` (default 24 hours)
  fails; a request taken and not reported started within 2 minutes goes
  back to the queue the first time (its claim stops working) and fails the
  second; a started request whose connector reports progress and then goes
  silent for 30 minutes fails; any other started request not finished
  within 12 hours fails. The sweep also cancels open requests that must
  stop (`Techat.Work.Rules.stop_reason/1`).
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Work.{Events, Request, Requests}

  @default_queue_timeout_hours 24
  @start_within_seconds 120
  # Matches connector's default ProgressEvery (60s in connector/internal/worker/run.go).
  @progress_interval_seconds 60
  @silent_fail_seconds 30 * 60
  @finish_within_seconds 12 * 60 * 60

  @doc "How many hours a queued request waits for a connector before failing."
  def queue_timeout_hours do
    :techat
    |> Application.get_env(Techat.Work, [])
    |> Keyword.get(:queue_timeout_hours, @default_queue_timeout_hours)
  end

  @doc "How many seconds of silence from a progress-reporting connector trigger the status warning."
  def silent_warning_seconds, do: 3 * @progress_interval_seconds

  @doc "Applies the time limits as of `now`, then rechecks the open requests."
  def sweep(now \\ DateTime.utc_now(:second)) do
    expire_queued(now)
    expire_hand_outs(now)
    expire_silent(now)
    warn_silent(now)
    expire_started(now)
    Requests.recheck(Request)
    :ok
  end

  defp expire_queued(now) do
    hours = queue_timeout_hours()
    cutoff = DateTime.add(now, -hours * 3600)
    unit = if hours == 1, do: "hour", else: "hours"
    reason = "no connector took it within #{hours} #{unit}"

    from(r in Request,
      where: r.status == "queued" and is_nil(r.handed_out_at) and r.inserted_at <= ^cutoff
    )
    |> Repo.all()
    |> Enum.each(&Requests.close(&1, ["queued"], "failed", reason))
  end

  defp expire_hand_outs(now) do
    cutoff = DateTime.add(now, -@start_within_seconds)

    from(r in Request,
      where: r.status == "queued" and not is_nil(r.handed_out_at) and r.handed_out_at <= ^cutoff
    )
    |> Repo.all()
    |> Enum.each(fn request ->
      if request.hand_outs >= 2 do
        Requests.close(request, ["queued"], "failed", "no connector reported it started")
      else
        requeue(request)
      end
    end)
  end

  # Back to the queue, conditional on the same hand-out, so a start
  # reported a moment ago stands.
  defp requeue(request) do
    {count, _} =
      Repo.update_all(
        from(r in Request,
          where: r.id == ^request.id and r.status == "queued",
          where: r.handed_out_at == ^request.handed_out_at
        ),
        set: [
          handed_out_at: nil,
          claim_hash: nil,
          machine: nil,
          updated_at: DateTime.utc_now(:second)
        ]
      )

    if count == 1, do: Events.announce(Repo.get!(Request, request.id), webhook?: false)
  end

  defp expire_silent(now) do
    cutoff = DateTime.add(now, -@silent_fail_seconds)

    from(r in Request,
      where: r.status == "started" and not is_nil(r.progress_at) and r.progress_at <= ^cutoff
    )
    |> Repo.all()
    |> Enum.each(fn request ->
      on = if request.machine, do: " on #{request.machine}", else: ""
      reason = "no word from the connector#{on} for 30 minutes"
      Requests.close(request, ["started"], "failed", reason)
    end)
  end

  # Re-announces each progress-reporting started request once when it crosses
  # the silence threshold so open room and Work pages redraw live.
  defp warn_silent(now) do
    cutoff = DateTime.add(now, -silent_warning_seconds())

    from(r in Request,
      where:
        r.status == "started" and not is_nil(r.progress_at) and
          r.progress_at <= ^cutoff and is_nil(r.silent_warned_at)
    )
    |> Repo.all()
    |> Enum.each(fn request ->
      {count, _} =
        Repo.update_all(
          from(r in Request,
            where:
              r.id == ^request.id and r.status == "started" and
                r.progress_at == ^request.progress_at and is_nil(r.silent_warned_at)
          ),
          set: [silent_warned_at: now]
        )

      if count == 1, do: Events.announce(Repo.get!(Request, request.id), webhook?: false)
    end)
  end

  defp expire_started(now) do
    cutoff = DateTime.add(now, -@finish_within_seconds)

    from(r in Request, where: r.status == "started" and r.started_at <= ^cutoff)
    |> Repo.all()
    |> Enum.each(&Requests.close(&1, ["started"], "failed", "did not finish within 12 hours"))
  end
end
