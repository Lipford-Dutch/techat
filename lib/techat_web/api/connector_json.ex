defmodule TechatWeb.Api.ConnectorJSON do
  @moduledoc """
  The one shape of a work request on the connector routes, as
  `docs/CONNECTOR-API.md` gives it: `scope` is the room and `source` the
  message and its thread. The claim is sent only with the take that
  handed it out. Times are ISO 8601 in UTC.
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
      reason: r.reason
    }

    if claim, do: Map.put(json, :claim, claim), else: json
  end

  defp iso(nil), do: nil
  defp iso(%DateTime{} = dt), do: dt |> DateTime.truncate(:second) |> DateTime.to_iso8601()
end
