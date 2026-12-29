defmodule Techat.Retention do
  @moduledoc "Deletes expired rows in small batches to keep SQLite write locks short."

  import Ecto.Query
  alias Techat.Repo

  @doc "Fetch ids in ascending order after the cursor. Returns the number deleted."
  def delete_in_batches(schema, batch_size, fetch_ids),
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
