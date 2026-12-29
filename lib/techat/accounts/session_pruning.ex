defmodule Techat.Accounts.SessionPruning do
  @moduledoc """
  Deletes sessions and reset links that can no longer be used: a session
  unused for 30 days and a reset link past its 24 hours
  (`Techat.Accounts.MemberToken`). The database deletes the push device a
  session turned on with it, so a browser that is no longer signed in gets
  no more notifications. Agent tokens share the table and never expire.

  Each batch is one statement that checks the age as it deletes, so a
  session used again in the meantime stays.
  """

  import Ecto.Query, warn: false

  alias Techat.Repo
  alias Techat.Accounts.MemberToken

  @batch_size 500

  @doc "Prunes expired sessions and reset links as of `now`."
  def prune(now \\ DateTime.utc_now(:second), batch_size \\ @batch_size) do
    session_cutoff = DateTime.add(now, -MemberToken.session_validity_in_days(), :day)
    reset_cutoff = DateTime.add(now, -MemberToken.reset_validity_in_hours(), :hour)

    %{
      sessions:
        from(t in MemberToken, where: t.context == "session" and t.used_at <= ^session_cutoff)
        |> delete_in_batches(batch_size, 0),
      resets:
        from(t in MemberToken,
          where: t.context == "reset_password" and t.inserted_at <= ^reset_cutoff
        )
        |> delete_in_batches(batch_size, 0)
    }
  end

  defp delete_in_batches(expired, batch_size, total) do
    ids = from(t in expired, order_by: t.id, limit: ^batch_size, select: t.id)
    {count, _} = Repo.delete_all(from(t in MemberToken, where: t.id in subquery(ids)))

    if count < batch_size,
      do: total + count,
      else: delete_in_batches(expired, batch_size, total + count)
  end
end
