defmodule Techat.Work.Queue do
  @moduledoc """
  The connector's side of work requests (`docs/CONNECTOR-API.md`): take the
  next request for the person's agents, report it started, finished or
  declined, and read it to see a cancel. Every function takes the
  connector, whose person is the one acting: a request for anyone else's
  agent is `{:error, :not_found}`. The rules are checked again on each
  call, so a request that must stop is cancelled before it is answered.

  Handing a request out is one conditional update, so two connectors
  asking at once never get the same one. Waiting for work listens on the
  person's queue topic and holds no database connection.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.Member
  alias Techat.Work.{Connector, ConnectorToken, Events, Request, Requests, Rules}

  @max_wait_seconds 25
  @decline_reasons %{
    "no_mapping" => "This room has no folder in your connector config, so nothing was started.",
    "agent_not_configured" =>
      "This agent is not in your connector config, so nothing was started.",
    "busy" =>
      "The agent was already running as many sessions as your connector config allows, so nothing was started."
  }

  @doc "The longest wait a take accepts, in seconds."
  def max_wait_seconds, do: @max_wait_seconds

  @doc "The codes `declined` takes."
  def decline_codes, do: @decline_reasons |> Map.keys() |> Enum.sort()

  @doc "What an exit status means, in words; nil for 0."
  def exit_reason(0), do: nil
  def exit_reason(125), do: "the connector stopped or restarted while the session was running"
  def exit_reason(126), do: "the folder or the program in the connector's config cannot be used"
  def exit_reason(127), do: "the program in the connector's config was not found"
  def exit_reason(n), do: "ended with exit status #{n}"

  ## Taking

  @doc """
  The next queued request for the person's agents, oldest first, handed to
  this caller alone: `{:ok, request, claim}`, or `:none` when none came
  within `wait` seconds (at most #{@max_wait_seconds}). `{:error,
  :revoked}` when the connector was revoked or its person deactivated
  while it waited: nothing is handed out then, and a waiting take ends as
  soon as that happens.
  """
  def take(%Connector{member_id: owner_id} = connector, wait)
      when is_integer(wait) and wait >= 0 do
    wait = min(wait, @max_wait_seconds)

    if wait == 0 do
      next(connector)
    else
      deadline = System.monotonic_time(:millisecond) + wait * 1000
      Events.subscribe_queue(owner_id)

      try do
        # Look after subscribing: work queued in between is not missed.
        take_until(connector, deadline)
      after
        Events.unsubscribe_queue(owner_id)
        flush_queued()
      end
    end
  end

  defp take_until(connector, deadline) do
    case next(connector) do
      :none ->
        left = deadline - System.monotonic_time(:millisecond)

        if left > 0 do
          receive do
            :work_queued -> take_until(connector, deadline)
            :connectors_changed -> take_until(connector, deadline)
          after
            left -> :none
          end
        else
          :none
        end

      found ->
        found
    end
  end

  defp flush_queued do
    receive do
      :work_queued -> flush_queued()
      :connectors_changed -> flush_queued()
    after
      0 -> :ok
    end
  end

  # The oldest request not handed out that may still go on; one that must
  # stop is cancelled on the way. Losing a race to another connector moves
  # on to the next.
  defp next(%Connector{member_id: owner_id} = connector) do
    if connector_valid?(connector) do
      candidates =
        from(r in Request,
          join: a in Member,
          on: a.id == r.agent_id,
          where: a.owner_id == ^owner_id,
          where: r.status == "queued" and is_nil(r.handed_out_at),
          order_by: [asc: r.id],
          limit: 10
        )
        |> Repo.all()

      case Enum.find_value(candidates, &hand_out(connector, &1)) do
        nil when length(candidates) == 10 -> next(connector)
        nil -> :none
        found -> found
      end
    else
      {:error, :revoked}
    end
  end

  # One conditional update hands the request out, and only while, in the
  # same statement, the connector still exists, its person is active and
  # still owns the agent.
  defp hand_out(connector, request) do
    case Rules.stop_reason(request) do
      nil ->
        {claim, digest} = ConnectorToken.build_claim()
        now = DateTime.utc_now(:second)

        {count, _} =
          Repo.update_all(
            from(r in Request,
              as: :request,
              where: r.id == ^request.id and r.status == "queued" and is_nil(r.handed_out_at),
              where: exists(valid_connector(connector)),
              where:
                exists(
                  from(a in Member,
                    where:
                      a.id == parent_as(:request).agent_id and
                        a.owner_id == ^connector.member_id
                  )
                )
            ),
            set: [handed_out_at: now, claim_hash: digest, updated_at: now],
            inc: [hand_outs: 1]
          )

        cond do
          count == 1 ->
            request = load(request.id)
            Events.announce(request)
            {:ok, request, claim}

          connector_valid?(connector) ->
            nil

          true ->
            {:error, :revoked}
        end

      reason ->
        Requests.close(request, Request.open_statuses(), "cancelled", reason)
        nil
    end
  end

  defp valid_connector(%Connector{id: id}) do
    from(c in Connector,
      join: m in Member,
      on: m.id == c.member_id,
      where: c.id == ^id and m.kind == "person" and is_nil(m.deactivated_at)
    )
  end

  defp connector_valid?(connector), do: Repo.exists?(valid_connector(connector))

  ## Reports

  @doc """
  The session began. `{:ok, request}` now started, or `{:conflict, message,
  request}` when it is not queued and handed out, or the claim is not the
  current one.
  """
  def started(%Connector{} = connector, id, claim) when is_binary(claim) do
    with {:ok, request} <- get(connector, id) do
      now = DateTime.utc_now(:second)

      update =
        from(r in Request,
          where: r.id == ^request.id and r.status == "queued" and not is_nil(r.handed_out_at),
          where: r.claim_hash == ^ConnectorToken.digest(claim)
        )

      case Repo.update_all(update, set: [status: "started", started_at: now, updated_at: now]) do
        {1, _} ->
          request = load(request.id)
          Events.announce(request)
          {:ok, request}

        {0, _} ->
          conflict(request, claim, "queued")
      end
    end
  end

  @doc """
  The session ended with `exit_status`: `finished` for 0, `failed` with the
  status in words for anything else. `{:conflict, message, request}` when
  it is not started or the claim is not the current one.
  """
  def finished(%Connector{} = connector, id, claim, exit_status)
      when is_binary(claim) and is_integer(exit_status) do
    with {:ok, request} <- get(connector, id) do
      status = if exit_status == 0, do: "finished", else: "failed"

      end_with(request, claim, "started", status, exit_reason(exit_status),
        exit_status: exit_status
      )
    end
  end

  @doc """
  The connector will not start the request (`code`, one of
  `decline_codes/0`): it fails with the reason in words. The same
  conflicts as `started/3`.
  """
  def declined(%Connector{} = connector, id, claim, code)
      when is_binary(claim) and is_map_key(@decline_reasons, code) do
    with {:ok, request} <- get(connector, id) do
      end_with(request, claim, "queued", "failed", Map.fetch!(@decline_reasons, code))
    end
  end

  defp end_with(request, claim, from_status, status, reason, extra \\ []) do
    now = DateTime.utc_now(:second)

    update =
      from(r in Request,
        where: r.id == ^request.id and r.status == ^from_status,
        where: r.claim_hash == ^ConnectorToken.digest(claim)
      )

    update =
      if from_status == "queued",
        do: where(update, [r], not is_nil(r.handed_out_at)),
        else: update

    set = [status: status, reason: reason, ended_at: now, updated_at: now] ++ extra

    case Repo.update_all(update, set: set) do
      {1, _} ->
        request = load(request.id)
        Events.announce(request)
        Techat.Push.work_ended(request)
        {:ok, request}

      {0, _} ->
        conflict(request, claim, from_status)
    end
  end

  # Why a report was refused, with the request as it stands.
  defp conflict(request, claim, wanted) do
    request = load(request.id)

    message =
      cond do
        request.status != wanted ->
          "This request is #{request.status}, so it cannot take that report."

        wanted == "queued" and is_nil(request.handed_out_at) ->
          "This request is not handed out. Take it with GET /api/connector/work first."

        request.claim_hash != ConnectorToken.digest(claim) ->
          "This claim is not the current one: the hand-out expired. Do not start a session."

        true ->
          "This request changed. Read it again."
      end

    {:conflict, message, request}
  end

  ## Reading

  @doc """
  A request for one of the person's agents as it stands. An open one that
  must stop is cancelled first, so a running session reads `cancelled`.
  """
  def get(%Connector{member_id: owner_id}, id) do
    with {:ok, id} <- Techat.Accounts.parse_id(id),
         %Request{} = request <-
           Repo.one(
             from(r in Request,
               join: a in Member,
               on: a.id == r.agent_id,
               where: r.id == ^id and a.owner_id == ^owner_id
             )
           ) || {:error, :not_found} do
      if Request.open?(request) do
        case Rules.stop_reason(request) do
          nil ->
            {:ok, load(request.id)}

          reason ->
            Requests.close(request, Request.open_statuses(), "cancelled", reason)
            {:ok, load(request.id)}
        end
      else
        {:ok, load(request.id)}
      end
    end
  end

  @doc false
  def load(id), do: Request |> Repo.get!(id) |> Repo.preload([:room, :requester, agent: :owner])
end
