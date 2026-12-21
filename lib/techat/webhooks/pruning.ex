defmodule Techat.Webhooks.Pruning do
  @moduledoc """
  Batched retention pruning for `webhook_deliveries`:

  - Delivered rows older than 7 days, always keeping each webhook's newest 5
    deliveries (what Connections displays).
  - Failed (and stale pending) rows older than 30 days.

  Deletes run in batches of 500 rows so an initial sweep on an old install
  never holds SQLite's write lock for long.
  """

  import Ecto.Query, warn: false

  alias Techat.Repo
  alias Techat.Webhooks
  alias Techat.Webhooks.Delivery

  @delivered_days 7
  @failed_days 30
  @batch_size 500

  @doc "Prunes expired webhook deliveries as of `now`."
  def prune(now \\ DateTime.utc_now(:second), batch_size \\ @batch_size) do
    delivered = prune_delivered(now, batch_size)
    failed = prune_failed(now, batch_size)
    %{delivered: delivered, failed: failed}
  end

  defp prune_delivered(now, batch_size) do
    cutoff = DateTime.add(now, -@delivered_days * 86_400, :second)
    keep = Webhooks.recent_limit()

    delete_in_batches(batch_size, fn limit ->
      ranked =
        from(d in Delivery,
          select: %{
            id: d.id,
            rn: over(row_number(), partition_by: d.webhook_id, order_by: [desc: d.id])
          }
        )

      from(d in Delivery,
        join: r in subquery(ranked),
        on: r.id == d.id,
        where: d.status == "delivered" and d.inserted_at < ^cutoff and r.rn > ^keep,
        select: d.id,
        limit: ^limit
      )
      |> Repo.all()
    end)
  end

  defp prune_failed(now, batch_size) do
    cutoff = DateTime.add(now, -@failed_days * 86_400, :second)

    delete_in_batches(batch_size, fn limit ->
      from(d in Delivery,
        where: d.status != "delivered" and d.inserted_at < ^cutoff,
        select: d.id,
        limit: ^limit
      )
      |> Repo.all()
    end)
  end

  defp delete_in_batches(batch_size, fetch_ids), do: do_delete(batch_size, fetch_ids, 0)

  defp do_delete(batch_size, fetch_ids, total) do
    case fetch_ids.(batch_size) do
      [] ->
        total

      ids ->
        {count, _} = Repo.delete_all(from(d in Delivery, where: d.id in ^ids))

        if length(ids) < batch_size,
          do: total + count,
          else: do_delete(batch_size, fetch_ids, total + count)
    end
  end
end
