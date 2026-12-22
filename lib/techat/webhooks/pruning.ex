defmodule Techat.Webhooks.Pruning do
  @moduledoc """
  Batched retention pruning for `webhook_deliveries`:

  - Delivered rows older than 7 days, always keeping each webhook's newest 5
    deliveries (what Connections displays).
  - Failed (and stale pending) rows older than 30 days.

  Each webhook's 5th-newest delivery id boundary is computed once per sweep
  via the `(webhook_id, id)` index, then older rows are deleted in batches
  of 500 walking forward by `id > cursor` so kept rows are passed at most
  once without holding SQLite's write lock for long.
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

    webhook_ids = Repo.all(from(d in Delivery, select: d.webhook_id, distinct: true))

    Enum.reduce(webhook_ids, 0, fn webhook_id, acc ->
      case boundary_id(webhook_id, keep) do
        nil ->
          acc

        boundary ->
          acc +
            delete_in_batches(batch_size, fn cursor, limit ->
              from(d in Delivery,
                where:
                  d.webhook_id == ^webhook_id and d.id > ^cursor and d.id < ^boundary and
                    d.status == "delivered" and d.inserted_at < ^cutoff,
                order_by: [asc: d.id],
                select: d.id,
                limit: ^limit
              )
              |> Repo.all()
            end)
      end
    end)
  end

  defp boundary_id(webhook_id, keep) do
    Repo.one(
      from(d in Delivery,
        where: d.webhook_id == ^webhook_id,
        order_by: [desc: d.id],
        offset: ^(keep - 1),
        limit: 1,
        select: d.id
      )
    )
  end

  defp prune_failed(now, batch_size) do
    cutoff = DateTime.add(now, -@failed_days * 86_400, :second)

    delete_in_batches(batch_size, fn cursor, limit ->
      from(d in Delivery,
        where: d.id > ^cursor and d.status in ["failed", "pending"] and d.inserted_at < ^cutoff,
        order_by: [asc: d.id],
        select: d.id,
        limit: ^limit
      )
      |> Repo.all()
    end)
  end

  defp delete_in_batches(batch_size, fetch_ids), do: do_delete(batch_size, fetch_ids, 0, 0)

  defp do_delete(batch_size, fetch_ids, cursor, total) do
    case fetch_ids.(cursor, batch_size) do
      [] ->
        total

      ids ->
        {count, _} = Repo.delete_all(from(d in Delivery, where: d.id in ^ids))

        if length(ids) < batch_size,
          do: total + count,
          else: do_delete(batch_size, fetch_ids, List.last(ids), total + count)
    end
  end
end
