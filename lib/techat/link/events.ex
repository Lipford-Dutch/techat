defmodule Techat.Link.Events do
  @moduledoc "One transactional inbox for signed pushes and pull recovery."
  import Ecto.Query
  alias Techat.{Accounts, Instance, Link, Repo}
  alias Techat.Chat.Room
  alias Techat.Link.{Activity, Connection, Contract, Delivery, Project, Receipt, Rooms}

  def page(c, params) do
    cursor = params["after"]

    with {:ok, limit} when limit <= 100 <- Accounts.parse_id(params["limit"] || "50"),
         {:ok, id} <- position(c, cursor) do
      rows =
        Repo.all(
          from d in Delivery,
            where: d.connection_id == ^c.id and d.id > ^id,
            order_by: d.id,
            limit: ^(limit + 1)
        )

      events = Enum.map(Enum.take(rows, limit), & &1.event)

      %{
        "protocol" => "link/v1",
        "events" => events,
        "has_more" => length(rows) > limit,
        "next_cursor" => if(events == [], do: cursor, else: List.last(events)["id"])
      }
    else
      :expired -> :cursor_expired
      _ -> :invalid_request
    end
  end

  defp position(_, nil), do: {:ok, 0}

  defp position(c, cursor) when is_binary(cursor) do
    case Repo.get_by(Delivery, event_id: cursor, connection_id: c.id) do
      nil -> :expired
      row -> {:ok, row.id}
    end
  end

  defp position(_, _), do: :invalid_request

  def accept(c, e) do
    with true <- c.peer["app"] == "cairn" and Contract.valid?("cairn-techat-events", e),
         true <- e["source"] == %{"app" => "cairn", "instance_id" => c.instance_id},
         true <-
           origins?(e["subject"], c.peer["origin"]) and origins?(e["data"], c.peer["origin"]),
         true <-
           Enum.all?(
             e["links"],
             &(&1["app"] == "techat" and
                 &1["instance_id"] in [nil, Instance.instance_id()] and
                 origins?(&1, Link.origin()))
           ),
         {:ok, room_ids} <- Repo.transact(fn -> record(c, e) end) do
      for room_id <- Enum.uniq(room_ids), do: Link.room_changed(room_id, :ok)
      :ok
    else
      {:error, :paused} -> {:error, :paused}
      _ -> :invalid_request
    end
  end

  def skip(c, e) do
    recorded =
      case e do
        %{"id" => id} when is_binary(id) and id != "" ->
          {n, _} =
            Repo.insert_all(
              Receipt,
              [%{connection_id: c.id, event_id: id, inserted_at: DateTime.utc_now(:second)}],
              on_conflict: :nothing
            )

          n == 1

        _ ->
          true
      end

    if recorded do
      Repo.update_all(from(x in Connection, where: x.id == ^c.id), inc: [skipped_events: 1])
      Link.admin_changed(:ok)
    end

    :ok
  end

  defp origins?(map, origin) when is_map(map),
    do:
      Enum.all?(map, fn
        {"url", url} ->
          String.starts_with?(url, origin <> "/") and
            not String.contains?(url, ["\\", "ldlink_", "ldpair_", "whsec_"])

        {_, v} ->
          origins?(v, origin)
      end)

  defp origins?(s, _) when is_binary(s), do: Techat.LogRedact.redact(s) == s

  defp origins?(_, _), do: true

  defp record(c, e) do
    unless Repo.get!(Connection, c.id).status == "active", do: Repo.rollback(:paused)

    {n, _} =
      Repo.insert_all(
        Receipt,
        [%{connection_id: c.id, event_id: e["id"], inserted_at: DateTime.utc_now(:second)}],
        on_conflict: :nothing
      )

    if n == 0 or
         (is_binary(e["cause"]) and
            Repo.exists?(from d in Delivery, where: d.event_id == ^e["cause"])) do
      {:ok, []}
    else
      room_ids =
        for ref <- e["links"],
            ref["type"] == "room",
            {:ok, id} <- [Accounts.parse_id(ref["id"])],
            %Room{} = room <- [Repo.get(Room, id)],
            room.kind != "direct",
            Rooms.room_url(room) == ref["url"] do
          apply_event(c, room, e)
          room.id
        end

      {:ok, room_ids}
    end
  end

  defp apply_event(c, room, %{"type" => "link." <> _ = action, "subject" => s}) do
    # A remote peer cannot grant itself access to a private room.
    if s["type"] == "project" and (room.kind == "open" or action == "link.deleted") do
      Rooms.mirror(c, room, s["id"], s["url"], action)
    end
  end

  defp apply_event(c, room, e) do
    data = e["data"]
    project = data["project"]

    if p =
         Repo.get_by(Project,
           room_id: room.id,
           connection_id: c.id,
           project_id: project["id"],
           url: project["url"]
         ) do
      entry = %{
        "kind" => "activity_summary",
        "system_entry" => true,
        "source_app" => "cairn",
        "room_id" => to_string(room.id),
        "body" => truncate_codepoints("Cairn: " <> summary(e["type"], data), 500),
        "url" => e["subject"]["url"],
        "occurred_at" => e["occurred_at"],
        "link_event_id" => e["id"]
      }

      unless Contract.valid?("techat-room-activity-entry", entry), do: Repo.rollback(:invalid)

      Repo.insert_all(
        Activity,
        [
          %{
            room_id: room.id,
            event_id: e["id"],
            entry: entry,
            inserted_at: DateTime.utc_now(:second)
          }
        ],
        on_conflict: :nothing
      )

      Repo.update_all(from(row in Project, where: row.id == ^p.id),
        set: [fetched: nil, archived: p.archived or e["type"] == "project.archived"]
      )
    end
  end

  defp truncate_codepoints(str, max) do
    str
    |> String.graphemes()
    |> Enum.reduce_while({[], 0}, fn grapheme, {acc, count} ->
      len = length(String.to_charlist(grapheme))

      if count + len <= max,
        do: {:cont, {[grapheme | acc], count + len}},
        else: {:halt, {acc, count}}
    end)
    |> elem(0)
    |> Enum.reverse()
    |> IO.iodata_to_binary()
  end

  defp summary("card.moved", d),
    do: "Card '#{d["card"]["title"]}' moved from #{d["from_column"]} to #{d["to_column"]}"

  defp summary("todo_list.completed", d),
    do:
      "To-do list '#{d["todo_list"]["name"]}' completed (#{d["progress"]["done"]} of #{d["progress"]["total"]} done)"

  defp summary("hill_chart.milestone", %{"milestone" => "done"} = d),
    do: "#{d["project"]["name"]} is done (hill chart reached 100)"

  defp summary("hill_chart.milestone", d), do: "#{d["project"]["name"]} is over the hill"

  defp summary("check_in.answered", d),
    do: "Check-in '#{d["check_in"]["question"]}' answered (#{d["answered_count"]} responses)"

  defp summary("project.archived", d), do: "Project '#{d["project"]["name"]}' archived"
end
