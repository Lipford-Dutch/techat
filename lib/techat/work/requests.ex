defmodule Techat.Work.Requests do
  @moduledoc """
  The people's side of work requests: asking an agent to start work on a
  message (an existing one, or one being posted), cancelling, the Work page
  and the status line under a message. Reached through `Techat.Work`.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}
  alias Techat.Chat
  alias Techat.Chat.{Access, Membership, Message, Room}
  alias Techat.Work.{Connector, Events, Request, Rules, Starter}

  @page_size 30
  @done_page_size 50
  @title_max 80
  # A connector that has not asked for work within this long is quiet.
  @quiet_after_seconds 120
  # The most requests the status line under one message shows.
  @shown_per_message 5

  @doc "How many requests one page of the Work page holds."
  def page_size, do: @page_size

  @doc "How many finished/cancelled requests one Done page holds."
  def done_page_size, do: @done_page_size

  ## Asking

  @doc """
  Asks `agent_id` to start work on an existing message, as the acting
  person. The message must be one they may read, not removed, and the rules
  of `Techat.Work.Rules.check_start/3` apply. Returns `{:ok, request}`, or
  `{:error, reason}`: those of `check_start/3`, `:already_asked` when this
  agent has an open request for this message, `:too_fast` past the
  per-member limit.
  """
  def ask_to_start(%Scope{} = scope, message_id, agent_id) do
    with {:ok, message} <- Chat.get_message(scope, message_id),
         true <- not Message.deleted?(message) || {:error, :not_found},
         {:ok, agent} <- fetch_agent(agent_id),
         :ok <- Rules.check_start(scope, message.room, agent),
         :ok <- Techat.Chat.ActionLimiter.hit(:work, scope.member.id),
         {:ok, request} <- Repo.transact(fn -> insert(scope, message, message.room, agent) end) do
      Events.announce(request)
      {:ok, request}
    end
  end

  def ask_to_start(_scope, _message_id, _agent_id), do: {:error, :not_found}

  @doc """
  Posts a message and asks the one agent it mentions to start work on it,
  in one transaction: when the message mentions no agent or more than one
  (`:one_agent`), or the rules refuse, nothing is posted and the reason
  comes back so the composer keeps the text. Otherwise as
  `Techat.Chat.create_message/5`, answering `{:ok, message}`.
  """
  def post_and_ask(%Scope{} = scope, %Room{} = room, attrs, files \\ []) do
    with :ok <- Techat.Chat.ActionLimiter.hit(:work, scope.member.id) do
      insert = fn message ->
        with {:ok, agent} <- one_agent(message, room) do
          insert(scope, %{message | room: room}, room, agent)
        end
      end

      with {:ok, message} <- Chat.create_message(scope, room, attrs, files, insert) do
        message.work_requests |> List.wrap() |> Events.announce()
        {:ok, message}
      end
    end
  end

  # The one active agent of the room the new message mentions.
  defp one_agent(%Message{mention_ids: ids}, room) do
    agents =
      from(a in Member,
        join: m in Membership,
        on: m.member_id == a.id and m.room_id == ^room.id,
        where: a.id in ^ids and a.kind == "agent" and is_nil(a.deactivated_at),
        preload: :owner
      )
      |> Repo.all()

    case agents do
      [agent] -> {:ok, agent}
      _ -> {:error, :one_agent}
    end
  end

  # Runs in a write transaction: the rules again, one open request per
  # agent and message, then the row.
  defp insert(scope, message, room, agent) do
    open? =
      Repo.exists?(
        from(r in Request,
          where: r.agent_id == ^agent.id and r.message_id == ^message.id,
          where: r.status in ^Request.open_statuses()
        )
      )

    with :ok <- Rules.check_start(scope, room, agent),
         true <- not open? || {:error, :already_asked} do
      %Request{
        agent_id: agent.id,
        requester_id: scope.member.id,
        room_id: room.id,
        message_id: message.id,
        thread_id: message.parent_id || message.id,
        title: title(message.body),
        text: text(message, room)
      }
      |> Repo.insert()
      |> case do
        {:ok, request} -> {:ok, %{request | agent: agent}}
        error -> error
      end
    end
  end

  @doc """
  The text a session is given: the message as it was typed (a mention
  reads `@Name`; files are left out), preceded by the thread's parent when
  asked on a thread reply (`In reply to Sam: …`), then a blank line and
  the link to its thread. Fixed when asked, so a later edit does not
  change it.
  """
  def text(%Message{} = message, %Room{} = room) do
    parts =
      [
        parent_context(message),
        case message.body |> plain() |> String.trim() do
          "" -> nil
          body -> body
        end,
        thread_url(message, room)
      ]
      |> Enum.reject(&is_nil/1)

    Enum.join(parts, "\n\n")
  end

  defp parent_context(%Message{parent_id: nil}), do: nil

  defp parent_context(%Message{parent_id: parent_id, parent: preloaded}) do
    parent =
      case preloaded do
        %Message{} = p -> Repo.preload(p, :author)
        _ -> Repo.get(Message, parent_id) |> Repo.preload(:author)
      end

    case parent do
      %Message{deleted_at: nil} = p ->
        who = if p.author, do: p.author.name, else: "someone"

        case p.body |> plain() |> String.trim() do
          "" -> "In reply to #{who}: (message with files)"
          body -> "In reply to #{who}: #{body}"
        end

      _ ->
        nil
    end
  end

  # The body as typed: a mention reads `@Name`; no mark survives, and the
  # message's files are never part of it.
  defp plain(body), do: Techat.Chat.Mentions.strip_marks(body || "")

  @doc "The link a person opens the message's thread with."
  def thread_url(%Message{} = message, %Room{slug: slug}) do
    TechatWeb.Endpoint.url() <> "/rooms/#{slug}/threads/#{message.parent_id || message.id}"
  end

  # The first line with words in it, cut to #{@title_max} characters.
  defp title(body) do
    line =
      body
      |> plain()
      |> String.split("\n")
      |> Enum.map(&String.trim/1)
      |> Enum.find("", &(&1 != ""))

    case String.slice(line, 0, @title_max) do
      "" -> "A message with files"
      title -> title
    end
  end

  defp fetch_agent(id) do
    with {:ok, id} <- Techat.Accounts.parse_id(id) do
      case Repo.get(Member, id) do
        %Member{kind: "agent"} = agent -> {:ok, Repo.preload(agent, :owner)}
        _ -> {:error, :not_found}
      end
    end
  end

  @doc """
  The agents the acting person may ask to start work in `room`: active,
  in the room, and theirs or allowing them. Empty where they may not post.
  """
  def startable_agents(%Scope{member: %Member{id: me}} = scope, %Room{} = room) do
    if Access.full_member?(scope) and Access.can_post?(scope, room) do
      from(a in Member,
        as: :agent,
        join: m in Membership,
        on: m.member_id == a.id and m.room_id == ^room.id,
        join: o in Member,
        on: o.id == a.owner_id and is_nil(o.deactivated_at),
        where: a.kind == "agent" and is_nil(a.deactivated_at),
        where:
          a.owner_id == ^me or
            exists(
              from(s in Starter,
                where: s.agent_id == parent_as(:agent).id and s.member_id == ^me
              )
            ),
        order_by: [asc: fragment("lower(?)", a.name), asc: a.id],
        preload: :owner
      )
      |> Repo.all()
    else
      []
    end
  end

  def startable_agents(_scope, _room), do: []

  ## Cancelling

  @doc """
  Cancels a queued or started request, by whoever asked or the agent's
  owner. `{:error, :not_found}` for anyone else; `{:error, :closed}` when
  it already ended.
  """
  def cancel(%Scope{member: %Member{id: me}} = scope, id) do
    with true <- Access.active?(scope) || {:error, :not_found},
         {:ok, id} <- Techat.Accounts.parse_id(id),
         %Request{} = request <-
           Repo.get(Request, id) |> Repo.preload(:agent) || {:error, :not_found},
         true <-
           (request.requester_id == me or request.agent.owner_id == me) || {:error, :not_found} do
      case close(request, ["queued", "started"], "cancelled", nil) do
        {:ok, request} -> {:ok, request}
        :stale -> {:error, :closed}
      end
    end
  end

  def cancel(_scope, _id), do: {:error, :not_found}

  @doc """
  Retries a failed work request by making a new request for the same
  message and agent through `ask_to_start/3`, so every rule (room access,
  one open request per agent and message, rate limit) applies.
  """
  def retry(%Scope{member: %Member{id: me}} = scope, id) do
    with true <- Access.active?(scope) || {:error, :not_found},
         {:ok, id} <- Techat.Accounts.parse_id(id),
         %Request{status: "failed"} = request <-
           Repo.get(Request, id) |> Repo.preload(:agent) || {:error, :not_found},
         true <-
           (request.requester_id == me or request.agent.owner_id == me) || {:error, :not_found} do
      ask_to_start(scope, request.message_id, request.agent_id)
    else
      %Request{} -> {:error, :not_failed}
      error -> error
    end
  end

  def retry(_scope, _id), do: {:error, :not_found}

  @doc false
  # Ends an open request in one conditional update, from one of `from`
  # statuses only, and announces it. `:stale` when it was no longer there.
  def close(%Request{} = request, from, status, reason, extra \\ []) do
    now = DateTime.utc_now(:second)

    {count, _} =
      Repo.update_all(
        from(r in Request, where: r.id == ^request.id and r.status in ^from),
        set: [status: status, reason: reason, ended_at: now, updated_at: now] ++ extra
      )

    if count == 1 do
      request = Repo.get!(Request, request.id) |> Repo.preload(:agent)
      Events.announce(request)
      Techat.Push.work_ended(request)
      {:ok, request}
    else
      :stale
    end
  end

  @doc false
  # Checks the open requests a query picks against the rules as they are
  # now, and cancels those that must stop, with the reason.
  def recheck(query) do
    from(r in query, where: r.status in ^Request.open_statuses())
    |> Repo.all()
    |> Enum.each(fn request ->
      case Rules.stop_reason(request) do
        nil -> :ok
        reason -> close(request, Request.open_statuses(), "cancelled", reason)
      end
    end)
  end

  ## Reading

  @doc """
  One work request visible to the acting member: whoever asked, the agent
  it is for, or the agent's owner. `{:error, :not_found}` for anyone else.
  """
  def get_request(%Scope{member: %Member{id: me}} = scope, id) do
    with true <- Access.active?(scope) || {:error, :not_found},
         {:ok, id} <- Techat.Accounts.parse_id(id),
         %Request{} = request <-
           Repo.get(Request, id) |> Repo.preload(:agent) || {:error, :not_found},
         true <-
           (request.requester_id == me or request.agent_id == me or request.agent.owner_id == me) ||
             {:error, :not_found} do
      {:ok, request}
    end
  end

  def get_request(_scope, _id), do: {:error, :not_found}

  @doc """
  One page of the Work page: the requests the acting person asked for and
  those for their agents, newest first, as `{requests, more?}`. Pages
  start at 1.
  """
  def list_requests(scope, page \\ 1)

  def list_requests(%Scope{member: %Member{id: me}} = scope, page)
      when is_integer(page) and page > 0 do
    if Access.active?(scope) do
      rows =
        from(r in Request,
          join: a in Member,
          on: a.id == r.agent_id,
          where: r.requester_id == ^me or a.owner_id == ^me,
          order_by: [desc: r.id],
          offset: ^((page - 1) * @page_size),
          limit: ^(@page_size + 1),
          preload: [:room, :requester, agent: :owner]
        )
        |> Repo.all()
        |> with_quiet()

      {Enum.take(rows, @page_size), length(rows) > @page_size}
    else
      {[], false}
    end
  end

  def list_requests(_scope, _page), do: {[], false}

  @doc """
  Counts of visible work requests for each tab (`:open`, `:failed`, `:done`),
  optionally filtered to one `agent_id`.
  """
  def tab_counts(scope, opts \\ [])

  def tab_counts(%Scope{member: %Member{id: me}} = scope, opts) do
    if Access.active?(scope) do
      agent_id = Keyword.get(opts, :agent_id)

      by_status =
        visible_query(me, agent_id)
        |> group_by([r], r.status)
        |> select([r], {r.status, count(r.id)})
        |> Repo.all()
        |> Map.new()

      %{
        open: Map.get(by_status, "queued", 0) + Map.get(by_status, "started", 0),
        failed: Map.get(by_status, "failed", 0),
        done: Map.get(by_status, "finished", 0) + Map.get(by_status, "cancelled", 0)
      }
    else
      %{open: 0, failed: 0, done: 0}
    end
  end

  def tab_counts(_scope, _opts), do: %{open: 0, failed: 0, done: 0}

  @doc """
  Lists work requests for one tab (`"open"`, `"failed"`, or `"done"`), newest
  first, returning `{requests, more?}`. Supports `:agent_id` and `:limit`
  (default #{@done_page_size} for `"done"`, 200 for `"open"` and `"failed"`).
  """
  def list_tab(scope, tab, opts \\ [])

  def list_tab(%Scope{member: %Member{id: me}} = scope, tab, opts) do
    if Access.active?(scope) do
      statuses = tab_statuses(tab)
      agent_id = Keyword.get(opts, :agent_id)
      default_limit = if tab == "done", do: @done_page_size, else: 200
      limit = max(Keyword.get(opts, :limit, default_limit), 1)

      rows =
        visible_query(me, agent_id)
        |> where([r], r.status in ^statuses)
        |> order_by([r], desc: r.id)
        |> limit(^(limit + 1))
        |> preload([:room, :requester, agent: :owner])
        |> Repo.all()
        |> with_quiet()

      {Enum.take(rows, limit), length(rows) > limit}
    else
      {[], false}
    end
  end

  def list_tab(_scope, _tab, _opts), do: {[], false}

  @doc """
  Returns the agent for a `/work?agent=ID` filter when the acting person
  owns it or has a visible work request for it; else `nil`.
  """
  def filter_agent(%Scope{member: %Member{id: me}} = scope, id) do
    with true <- Access.active?(scope),
         {:ok, agent_id} <- Techat.Accounts.parse_id(id),
         %Member{kind: "agent"} = agent <- Repo.get(Member, agent_id) |> Repo.preload(:owner),
         true <-
           agent.owner_id == me or
             Repo.exists?(visible_query(me, agent_id)) do
      agent
    else
      _ -> nil
    end
  end

  def filter_agent(_scope, _id), do: nil

  defp visible_query(me, nil) do
    from(r in Request,
      join: a in Member,
      on: a.id == r.agent_id,
      where: r.requester_id == ^me or a.owner_id == ^me
    )
  end

  defp visible_query(me, agent_id) when is_integer(agent_id) do
    from(r in Request,
      join: a in Member,
      on: a.id == r.agent_id,
      where: (r.requester_id == ^me or a.owner_id == ^me) and r.agent_id == ^agent_id
    )
  end

  defp tab_statuses("failed"), do: ["failed"]
  defp tab_statuses("done"), do: ["finished", "cancelled"]
  defp tab_statuses(_open), do: ["queued", "started"]

  @doc false
  # The preload for a message's `work_requests` (see `Message.shown/0`):
  # the newest few per message, oldest first, each with its agent, owner
  # and requester, and whether its owner's connectors are quiet.
  def for_messages(message_ids) do
    from(r in Request,
      where: r.message_id in ^message_ids,
      order_by: [asc: r.id],
      preload: [:requester, agent: :owner]
    )
    |> Repo.all()
    |> Enum.group_by(& &1.message_id)
    |> Enum.flat_map(fn {_id, requests} -> Enum.take(requests, -@shown_per_message) end)
    |> with_quiet()
  end

  # Marks each queued request not yet handed out whose owner has no
  # connector that checked in lately.
  defp with_quiet(requests) do
    owners =
      for r <- requests, r.status == "queued", is_nil(r.handed_out_at), uniq: true do
        r.agent.owner_id
      end

    heard =
      if owners == [] do
        MapSet.new()
      else
        since = DateTime.add(DateTime.utc_now(:second), -@quiet_after_seconds)

        from(c in Connector,
          where: c.member_id in ^owners and c.last_seen_at >= ^since,
          distinct: true,
          select: c.member_id
        )
        |> Repo.all()
        |> MapSet.new()
      end

    for r <- requests do
      quiet? =
        r.status == "queued" and is_nil(r.handed_out_at) and
          not MapSet.member?(heard, r.agent.owner_id)

      %{r | connector_quiet?: quiet?}
    end
  end
end
