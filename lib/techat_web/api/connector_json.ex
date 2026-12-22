defmodule TechatWeb.Api.ConnectorJSON do
  @moduledoc """
  The one shape of a work request on the connector routes, as
  `docs/CONNECTOR-API.md` gives it: `scope` is the room and `source` the
  message and its thread. The claim is sent only with the take that
  handed it out. `machine` names the machine whose connector took it, and
  `progress` is the latest progress line a running session reported. Times are ISO 8601 in UTC.
  """

  alias Techat.Work.Request

  @doc "A request, with `claim` only when given."
  def work(%Request{} = r, claim \\ nil) do
    base = TechatWeb.Endpoint.url()

    json = %{
      id: r.id,
      status: r.status,
      agent: %{id: r.agent.id, name: r.agent.name},
      scope: %{kind: "room", id: r.room.id, name: r.room.name, slug: r.room.slug},
      source: %{
        kind: "message",
        id: r.message_id,
        thread: r.thread_id,
        title: r.title,
        url: base <> "/rooms/#{r.room.slug}/threads/#{r.thread_id}"
      },
      text: r.text,
      requested_by: %{id: r.requester.id, name: r.requester.name},
      requested_at: iso(r.inserted_at),
      handed_out: Request.handed_out?(r),
      started_at: iso(r.started_at),
      ended_at: iso(r.ended_at),
      exit_status: r.exit_status,
      reason: r.reason,
      machine: r.machine,
      progress: progress_line(r),
      progress_interval_seconds: r.progress_interval_seconds
    }

    if claim, do: Map.put(json, :claim, claim), else: json
  end

  @doc "The answer to a progress report: the line as kept, with its request's id."
  def progress(%Request{} = r) do
    r |> progress_line() |> Map.put(:work_id, r.id)
  end

  defp progress_line(%Request{progress: nil}), do: nil

  defp progress_line(%Request{} = r),
    do: %{kind: r.progress_kind, message: r.progress, at: iso(r.progress_at)}

  defp iso(nil), do: nil
  defp iso(%DateTime{} = dt), do: dt |> DateTime.truncate(:second) |> DateTime.to_iso8601()
end
