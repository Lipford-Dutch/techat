defmodule Techat.Work.Timeouts do
  @moduledoc """
  The contract's time limits, applied by `sweep/1`: a request taken and
  not reported started within 2 minutes goes back to the queue the first
  time (its claim stops working) and fails the second; a request started
  and not finished within 12 hours fails. The sweep also cancels open
  requests that must stop (`Techat.Work.Rules.stop_reason/1`).
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Work.{Events, Request, Requests}

  @start_within_seconds 120
  @finish_within_seconds 12 * 60 * 60

  @doc "Applies the time limits as of `now`, then rechecks the open requests."
  def sweep(now \\ DateTime.utc_now(:second)) do
    expire_hand_outs(now)
    expire_started(now)
    Requests.recheck(Request)
    :ok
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

  defp expire_started(now) do
    cutoff = DateTime.add(now, -@finish_within_seconds)

    from(r in Request, where: r.status == "started" and r.started_at <= ^cutoff)
    |> Repo.all()
    |> Enum.each(&Requests.close(&1, ["started"], "failed", "did not finish within 12 hours"))
  end
end
