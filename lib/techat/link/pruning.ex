defmodule Techat.Link.Pruning do
  @moduledoc """
  Batched retention pruning for Link's tables:

  - `link_outbox_events`: rows delivered more than 7 days ago (`due IS NULL`,
    `error IS NULL`, `attempts > 0`, `attempted_at < now - 7d`).
  - `link_activities`: rows older than 90 days, always keeping the newest 20
    per room (what a room's Cairn strip displays).

  `link_received_events` (receipts) are never pruned: pull recovery on `410`
  resets the cursor and pulls the peer's entire retained outbox again, and
  techat does not know how long a peer retains events. Keeping every small
  receipt row prevents re-applying old links, archives or activities.

  Each room's 20th-newest activity id boundary is computed once per sweep
  via the `(room_id, id)` index, then older rows are deleted in batches of
  500 walking forward by `id > cursor` so kept rows are passed at most once
  without holding SQLite's write lock for long.
  """

  import Ecto.Query, warn: false

  alias Techat.Repo
  alias Techat.Link.{Activity, Delivery}

  @outbox_days 7
  @activity_days 90
  @activity_keep_per_room 20
  @batch_size 500

  @doc "Prunes expired Link outbox and activity rows as of `now`."
  def prune(now \\ DateTime.utc_now(:second), batch_size \\ @batch_size) do
    %{
      outbox: prune_outbox(now, batch_size),
      activities: prune_activities(now, batch_size)
    }
  end

  defp prune_outbox(now, batch_size) do
    cutoff_iso =
      now
      |> DateTime.add(-@outbox_days * 86_400, :second)
      |> DateTime.truncate(:second)
      |> Map.put(:microsecond, {0, 6})
      |> DateTime.to_iso8601()

    delete_in_batches(Delivery, batch_size, fn cursor, limit ->
      from(d in Delivery,
        where:
          d.id > ^cursor and is_nil(d.due) and is_nil(d.error) and d.attempts > 0 and
            not is_nil(d.attempted_at) and d.attempted_at < ^cutoff_iso,
        order_by: [asc: d.id],
        select: d.id,
        limit: ^limit
      )
      |> Repo.all()
    end)
  end

  defp prune_activities(now, batch_size) do
    cutoff = DateTime.add(now, -@activity_days * 86_400, :second)
    room_ids = Repo.all(from(a in Activity, select: a.room_id, distinct: true))

    Enum.reduce(room_ids, 0, fn room_id, acc ->
      case activity_boundary_id(room_id) do
        nil ->
          acc

        boundary ->
          acc +
            delete_in_batches(Activity, batch_size, fn cursor, limit ->
              from(a in Activity,
                where:
                  a.room_id == ^room_id and a.id > ^cursor and a.id < ^boundary and
                    not is_nil(a.inserted_at) and a.inserted_at < ^cutoff,
                order_by: [asc: a.id],
                select: a.id,
                limit: ^limit
              )
              |> Repo.all()
            end)
      end
    end)
  end

  defp activity_boundary_id(room_id) do
    Repo.one(
      from(a in Activity,
        where: a.room_id == ^room_id,
        order_by: [desc: a.id],
        offset: ^(@activity_keep_per_room - 1),
        limit: 1,
        select: a.id
      )
    )
  end

  defp delete_in_batches(schema, batch_size, fetch_ids),
    do: do_delete(schema, batch_size, fetch_ids, 0, 0)

  defp do_delete(schema, batch_size, fetch_ids, cursor, total) do
    case fetch_ids.(cursor, batch_size) do
      [] ->
        total

      ids ->
        {count, _} = Repo.delete_all(from(row in schema, where: row.id in ^ids))

        if length(ids) < batch_size,
          do: total + count,
          else: do_delete(schema, batch_size, fetch_ids, List.last(ids), total + count)
    end
  end
end
