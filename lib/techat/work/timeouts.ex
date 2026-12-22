defmodule Techat.Work.Timeouts do
  @moduledoc """
  The contract's time limits, applied by `sweep/1`: a queued request that
  no connector takes within `queue_timeout_hours/0` (default 24 hours)
  fails; a request taken and not reported started within 2 minutes goes
  back to the queue the first time (its claim stops working) and fails the
  second; a started request whose connector reports progress and then goes
  silent reads "no word since" after three of its progress intervals and
  fails after ten of them, never sooner than 30 minutes; any other started
  request not finished within 12 hours fails. The interval is what the
  connector said when it reported the request started
  (`progress_interval_seconds`, 10 seconds to 1 hour), or 60 seconds, the
  Go connector's `ProgressEvery`, when it said nothing. The sweep also cancels open requests that must
  stop (`Techat.Work.Rules.stop_reason/1`).
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Work.{Events, Request, Requests}

  @default_queue_timeout_hours 24
  @start_within_seconds 120
  # The interval assumed when a connector says nothing: the Go connector's
  # default ProgressEvery (connector/internal/worker/run.go).
  @default_progress_interval_seconds 60
  @progress_interval_range 10..3600
  @silent_warning_intervals 3
  @silent_fail_intervals 10
  @min_silent_fail_seconds 30 * 60
  @finish_within_seconds 12 * 60 * 60

  @doc "How many hours a queued request waits for a connector before failing."
  def queue_timeout_hours do
    :techat
    |> Application.get_env(Techat.Work, [])
    |> Keyword.get(:queue_timeout_hours, @default_queue_timeout_hours)
  end

  @doc "The progress intervals a connector may state, in seconds."
  def progress_interval_range, do: @progress_interval_range

  @doc "How often the request's connector reports progress, in seconds: what it said, or 60."
  def progress_interval_seconds(%Request{progress_interval_seconds: s}) when is_integer(s), do: s
  def progress_interval_seconds(%Request{}), do: @default_progress_interval_seconds

  @doc "How many seconds of silence from a progress-reporting connector trigger the status warning."
  def silent_warning_seconds(%Request{} = request),
    do: @silent_warning_intervals * progress_interval_seconds(request)

  @doc "How many seconds of silence from a progress-reporting connector fail the request."
  def silent_fail_seconds(%Request{} = request),
    do: max(@silent_fail_intervals * progress_interval_seconds(request), @min_silent_fail_seconds)

  defp silent_for?(%Request{progress_at: at}, now, seconds),
    do: DateTime.diff(now, at) >= seconds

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

  # Each request's limit depends on its own interval, so the few started
  # requests with progress are read and compared here, not in the query.
  defp expire_silent(now) do
    from(r in Request, where: r.status == "started" and not is_nil(r.progress_at))
    |> Repo.all()
    |> Enum.filter(&silent_for?(&1, now, silent_fail_seconds(&1)))
    |> Enum.each(fn request ->
      on = if request.machine, do: " on #{request.machine}", else: ""
      reason = "no word from the connector#{on} for #{duration(silent_fail_seconds(request))}"
      Requests.close(request, ["started"], "failed", reason)
    end)
  end

  # Whole minutes, or whole hours from two hours on.
  defp duration(seconds) do
    minutes = div(seconds + 59, 60)

    cond do
      minutes >= 120 and rem(minutes, 60) == 0 -> "#{div(minutes, 60)} hours"
      minutes == 1 -> "1 minute"
      true -> "#{minutes} minutes"
    end
  end

  # Re-announces each progress-reporting started request once when it crosses
  # the silence threshold so open room and Work pages redraw live.
  defp warn_silent(now) do
    from(r in Request,
      where:
        r.status == "started" and not is_nil(r.progress_at) and is_nil(r.silent_warned_at)
    )
    |> Repo.all()
    |> Enum.filter(&silent_for?(&1, now, silent_warning_seconds(&1)))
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
