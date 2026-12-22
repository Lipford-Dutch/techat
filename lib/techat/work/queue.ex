defmodule Techat.Work.Queue do
  @moduledoc """
  The connector's side of work requests (`docs/CONNECTOR-API.md`): take the
  next request for the person's agents (or only some of them), report it
  started, finished or declined, report progress while it runs, and read
  it to see a cancel. Every function takes the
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
  @progress_kinds ~w(info tool error)
  @progress_max 200
  @requeue_decline_codes ~w(no_mapping agent_not_configured)
  @seen_recently_seconds 300
  @decline_reasons %{
    "no_mapping" => "This room has no folder in your connector config, so nothing was started.",
    "agent_not_configured" =>
      "This agent is not in your connector config, so nothing was started.",
    "busy" =>
      "The agent was already running as many sessions as your connector config allows, so nothing was started."
  }

  @doc "The longest wait a take accepts, in seconds."
  def max_wait_seconds, do: @max_wait_seconds

  @doc "The kinds a progress line may have; the first is the default."
  def progress_kinds, do: @progress_kinds

  @doc "The longest progress line kept, in characters; longer ones are cut."
  def progress_max, do: @progress_max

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
  within `wait` seconds (at most #{@max_wait_seconds}). With `agent_ids`, a
  list of agent ids, only requests for those agents are handed out, so a
  connector whose other agents are busy still takes work for its free
  ones; `nil` takes work for any of the person's agents. `{:error,
  :revoked}` when the connector was revoked or its person deactivated
  while it waited: nothing is handed out then, and a waiting take ends as
  soon as that happens.
  """
  def take(%Connector{member_id: owner_id} = connector, wait, agent_ids \\ nil)
      when is_integer(wait) and wait >= 0 and (is_nil(agent_ids) or is_list(agent_ids)) do
    wait = min(wait, @max_wait_seconds)
    filter = agent_ids

    if wait == 0 do
      next(connector, filter)
    else
      deadline = System.monotonic_time(:millisecond) + wait * 1000
      Events.subscribe_queue(owner_id)

      try do
        # Look after subscribing: work queued in between is not missed.
        take_until(connector, filter, deadline)
      after
        Events.unsubscribe_queue(owner_id)
        flush_queued()
      end
    end
  end

  defp take_until(connector, filter, deadline) do
    case next(connector, filter) do
      :none ->
        left = deadline - System.monotonic_time(:millisecond)

        if left > 0 do
          receive do
            :work_queued -> take_until(connector, filter, deadline)
            :connectors_changed -> take_until(connector, filter, deadline)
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
  defp next(%Connector{member_id: owner_id} = connector, filter) do
    if connector_valid?(connector) do
      candidates =
        from(r in Request,
          as: :request,
          join: a in Member,
          on: a.id == r.agent_id,
          where: a.owner_id == ^owner_id,
          where: r.status == "queued" and is_nil(r.handed_out_at),
          where:
            not exists(
              from(d in "work_request_declines",
                where:
                  d.work_request_id == parent_as(:request).id and d.connector_id == ^connector.id,
                select: 1
              )
            ),
          order_by: [asc: r.id],
          limit: 10
        )
        |> only_agents(filter)
        |> Repo.all()

      case Enum.find_value(candidates, &hand_out(connector, &1)) do
        nil when length(candidates) == 10 -> next(connector, filter)
        nil -> :none
        found -> found
      end
    else
      {:error, :revoked}
    end
  end

  defp only_agents(query, nil), do: query
  defp only_agents(query, ids), do: where(query, [r], r.agent_id in ^ids)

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
            set: [
              handed_out_at: now,
              claim_hash: digest,
              machine: connector.machine,
              progress: nil,
              progress_kind: nil,
              progress_at: nil,
              silent_warned_at: nil,
              updated_at: now
            ],
            inc: [hand_outs: 1]
          )

        cond do
          count == 1 ->
            request = load(request.id)
            Events.announce(request, webhook?: false)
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
  current one. `progress_interval` is how often the connector said it
  will report progress, in seconds (already within
  `Techat.Work.Timeouts.progress_interval_range/0`), or nil.
  """
  def started(%Connector{} = connector, id, claim, progress_interval \\ nil)
      when is_binary(claim) and (is_nil(progress_interval) or is_integer(progress_interval)) do
    with {:ok, request} <- get(connector, id) do
      now = DateTime.utc_now(:second)

      update =
        from(r in Request,
          where: r.id == ^request.id and r.status == "queued" and not is_nil(r.handed_out_at),
          where: r.claim_hash == ^ConnectorToken.digest(claim)
        )

      set = [
        status: "started",
        started_at: now,
        progress_interval_seconds: progress_interval,
        updated_at: now
      ]

      case Repo.update_all(update, set: set) do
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
  `decline_codes/0`). For `no_mapping` or `agent_not_configured`, the
  request goes back in the queue (not to be handed to this connector
  again) while another connector of the owner seen in the last few minutes
  has not declined it; otherwise it fails with the reason in words. The
  same conflicts as `started/3`.
  """
  def declined(%Connector{} = connector, id, claim, code)
      when is_binary(claim) and is_map_key(@decline_reasons, code) do
    with {:ok, request} <- get(connector, id) do
      if code in @requeue_decline_codes do
        decline_or_requeue(connector, request, claim, code)
      else
        end_with(request, claim, "queued", "failed", Map.fetch!(@decline_reasons, code))
      end
    end
  end

  defp decline_or_requeue(connector, request, claim, code) do
    digest = ConnectorToken.digest(claim)
    now = DateTime.utc_now(:second)
    cutoff = DateTime.add(now, -@seen_recently_seconds)

    result =
      Repo.transact(fn ->
        held_query =
          from(r in Request,
            where: r.id == ^request.id and r.status == "queued" and not is_nil(r.handed_out_at),
            where: r.claim_hash == ^digest
          )

        if Repo.exists?(held_query) do
          Repo.insert_all(
            "work_request_declines",
            [
              %{
                work_request_id: request.id,
                connector_id: connector.id,
                reason: code,
                inserted_at: now
              }
            ],
            on_conflict: :nothing
          )

          other_connector? =
            Repo.exists?(
              from(c in Connector,
                as: :connector,
                where: c.member_id == ^connector.member_id and c.id != ^connector.id,
                where: c.last_seen_at >= ^cutoff,
                where:
                  not exists(
                    from(d in "work_request_declines",
                      where:
                        d.work_request_id == ^request.id and
                          d.connector_id == parent_as(:connector).id,
                      select: 1
                    )
                  )
              )
            )

          if other_connector? do
            case Repo.update_all(held_query,
                   set: [
                     handed_out_at: nil,
                     claim_hash: nil,
                     machine: nil,
                     hand_outs: 0,
                     updated_at: now
                   ]
                 ) do
              {1, _} -> {:ok, :requeued}
              {0, _} -> {:error, :conflict}
            end
          else
            case Repo.update_all(held_query,
                   set: [
                     status: "failed",
                     reason: Map.fetch!(@decline_reasons, code),
                     ended_at: now,
                     updated_at: now
                   ]
                 ) do
              {1, _} -> {:ok, :failed}
              {0, _} -> {:error, :conflict}
            end
          end
        else
          {:error, :conflict}
        end
      end)

    case result do
      {:ok, :requeued} ->
        request = load(request.id)
        Events.announce(request, webhook?: false)
        {:ok, request}

      {:ok, :failed} ->
        request = load(request.id)
        Events.announce(request)
        Techat.Push.work_ended(request)
        {:ok, request}

      {:error, :conflict} ->
        conflict(request, claim, "queued")
    end
  end

  @doc """
  A progress line from the connector running the request: `kind` (one of
  `progress_kinds/0`) and `message`, already tidied to one line of at
  most #{@progress_max} characters. It is kept as the request's latest
  progress, with when, and shown in its status line. `{:conflict,
  message, request}` when it is not started or the claim is not the
  current one.
  """
  def progress(%Connector{} = connector, id, claim, kind, message)
      when is_binary(claim) and kind in @progress_kinds and is_binary(message) do
    with {:ok, request} <- get(connector, id) do
      now = DateTime.utc_now(:second)

      update =
        from(r in Request,
          where: r.id == ^request.id and r.status == "started",
          where: r.claim_hash == ^ConnectorToken.digest(claim)
        )

      set = [
        progress: message,
        progress_kind: kind,
        progress_at: now,
        silent_warned_at: nil,
        updated_at: now
      ]

      set =
        if connector.machine, do: Keyword.put(set, :machine, connector.machine), else: set

      case Repo.update_all(update, set: set) do
        {1, _} ->
          request = load(request.id)
          Events.announce(request, webhook?: false)
          {:ok, request}

        {0, _} ->
          conflict(request, claim, "started")
      end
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
