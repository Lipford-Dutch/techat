defmodule Techat.Link.Pruning do
  @moduledoc """
  Batched retention pruning for Link's tables:

  - `link_outbox_events`: rows delivered more than 7 days ago (`due IS NULL`,
    `error IS NULL`, `attempts > 0`, `attempted_at < now - 7d`).
  - `link_received_events` (receipts): rows older than 30 days. Signed pushes
    are rejected after 5 minutes (`Techat.Webhooks.Signature`) and outbox
    retries/retention stay within 7 days, so 30 days is safely longer than
    every replay window.
  - `link_activities`: rows older than 90 days, always keeping the newest 20
    per room (what a room's Cairn strip displays).

  Deletes run in batches of 500 rows so an initial sweep on an old install
  never holds SQLite's write lock for long.
  """

  import Ecto.Query, warn: false

  alias Techat.Repo
  alias Techat.Link.{Activity, Delivery, Receipt}

  @outbox_days 7
  @receipt_days 30
  @activity_days 90
  @activity_keep_per_room 20
  @batch_size 500

  @doc "Prunes expired Link outbox, receipt and activity rows as of `now`."
  def prune(now \\ DateTime.utc_now(:second), batch_size \\ @batch_size) do
    %{
      outbox: prune_outbox(now, batch_size),
      receipts: prune_receipts(now, batch_size),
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

    delete_in_batches(Delivery, batch_size, fn limit ->
      from(d in Delivery,
        where:
          is_nil(d.due) and is_nil(d.error) and d.attempts > 0 and
            not is_nil(d.attempted_at) and d.attempted_at < ^cutoff_iso,
        select: d.id,
        limit: ^limit
      )
      |> Repo.all()
    end)
  end

  defp prune_receipts(now, batch_size) do
    cutoff = DateTime.add(now, -@receipt_days * 86_400, :second)

    delete_in_batches(Receipt, batch_size, fn limit ->
      from(r in Receipt,
        where: not is_nil(r.inserted_at) and r.inserted_at < ^cutoff,
        select: r.id,
        limit: ^limit
      )
      |> Repo.all()
    end)
  end

  defp prune_activities(now, batch_size) do
    cutoff = DateTime.add(now, -@activity_days * 86_400, :second)

    delete_in_batches(Activity, batch_size, fn limit ->
      ranked =
        from(a in Activity,
          select: %{
            id: a.id,
            rn: over(row_number(), partition_by: a.room_id, order_by: [desc: a.id])
          }
        )

      from(a in Activity,
        join: r in subquery(ranked),
        on: r.id == a.id,
        where:
          not is_nil(a.inserted_at) and a.inserted_at < ^cutoff and
            r.rn > ^@activity_keep_per_room,
        select: a.id,
        limit: ^limit
      )
      |> Repo.all()
    end)
  end

  defp delete_in_batches(schema, batch_size, fetch_ids),
    do: do_delete(schema, batch_size, fetch_ids, 0)

  defp do_delete(schema, batch_size, fetch_ids, total) do
    case fetch_ids.(batch_size) do
      [] ->
        total

      ids ->
        {count, _} = Repo.delete_all(from(row in schema, where: row.id in ^ids))

        if length(ids) < batch_size,
          do: total + count,
          else: do_delete(schema, batch_size, fetch_ids, total + count)
    end
  end
end
