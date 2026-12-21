defmodule Techat.Accounts.Agents do
  @moduledoc """
  Agents: members of kind `agent` that belong to the person who added them.
  A person adds, renames and revokes their own agents, makes a new token for
  one, and adds it to rooms they are in themselves or removes it; the owner
  of the install may revoke any agent and take any agent out of a room they
  may read, but adds no one else's agent anywhere. An agent is a member of a
  room only while its owner is. An agent's token is shown once and stored only as a SHA-256
  hash (`Techat.Accounts.AgentToken`).
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Admin, AgentToken, Member, MemberToken, Scope}
  alias Techat.Chat.{Access, Events, Membership, Room}
  alias Techat.Questions.Question
  alias Techat.Work.{Connector, Request}

  @list_limit 200

  ## Adding and listing

  @doc "A changeset for the add and rename forms."
  def change_agent(attrs \\ %{}), do: Member.agent_changeset(%Member{kind: "agent"}, attrs)

  @doc """
  Adds an agent owned by the acting person, with its first token. Returns
  `{:ok, agent, token}`; the token is shown once and never again.
  `{:error, :too_fast}` past the rate in `Techat.Chat.ActionLimiter`
  (adding agents and making tokens share it).
  """
  def add_agent(%Scope{} = scope, attrs) do
    changeset =
      Member.agent_changeset(%Member{kind: "agent", owner_id: scope.member.id}, attrs)

    with true <- acting_person?(scope) || {:error, :not_found},
         true <- changeset.valid? || {:error, Map.put(changeset, :action, :insert)},
         :ok <- Techat.Chat.ActionLimiter.hit(:agent, scope.member.id) do
      Repo.transact(fn ->
        # Checked again under the write lock: a person made a guest a
        # moment ago adds no agent (`Techat.Accounts.Admin.make_guest/3`).
        with true <- acting_person?(scope) || {:error, :not_found},
             {:ok, agent} <- Repo.insert(changeset) do
          {token, record} = AgentToken.build(agent)
          Repo.insert!(record)
          {:ok, {Repo.preload(agent, :owner), token}}
        end
      end)
      |> case do
        {:ok, {agent, token}} ->
          announce_changed(agent.owner_id)
          {:ok, agent, token}

        error ->
          error
      end
    end
  end

  def add_agent(_scope, _attrs), do: {:error, :not_found}

  @doc """
  The acting person's own agents, active first, then by name, at most
  #{@list_limit}, each with its owner and the time its token was last used
  (`last_used_at`, nil when never).
  """
  def list_agents(%Scope{member: %Member{id: me}} = scope) do
    if acting_person?(scope),
      do: agents_query() |> where([a], a.owner_id == ^me) |> all_with_use(),
      else: []
  end

  def list_agents(_scope), do: []

  @doc """
  For the owner of the install: everyone else's agents, the same way. Empty
  for anyone else.
  """
  def list_other_agents(%Scope{member: %Member{id: me}} = scope) do
    if acting_person?(scope) and Admin.owner?(scope),
      do: agents_query() |> where([a], a.owner_id != ^me) |> all_with_use(),
      else: []
  end

  def list_other_agents(_scope), do: []

  defp agents_query do
    from(a in Member,
      where: a.kind == "agent",
      order_by: [
        asc: not is_nil(a.deactivated_at),
        asc: fragment("lower(?)", a.name),
        asc: a.id
      ],
      limit: @list_limit,
      preload: :owner
    )
  end

  defp all_with_use(query) do
    agents = Repo.all(query)
    used = last_active(Enum.map(agents, & &1.id))
    Enum.map(agents, &Map.put(&1, :last_used_at, used[&1.id]))
  end

  @doc "When each of these agents last used its token, by id; one that never has is left out."
  def last_active([]), do: %{}

  def last_active(ids) do
    from(t in MemberToken,
      where: t.member_id in ^ids and t.context == "agent" and not is_nil(t.used_at),
      group_by: t.member_id,
      select: {t.member_id, max(t.used_at)}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  The acting person's own active agents (excluding room alert endpoints),
  by name, with their current state for the sidebar.
  """
  def list_sidebar_agents(
        %Scope{member: %Member{id: me, kind: "person", deactivated_at: nil}} = scope
      ) do
    agents =
      from(a in Member,
        as: :agent,
        where: a.kind == "agent" and a.owner_id == ^me and is_nil(a.deactivated_at),
        where:
          not exists(from(h in Techat.RoomAlerts.Hook, where: h.agent_id == parent_as(:agent).id)),
        order_by: [asc: fragment("lower(?)", a.name), asc: a.id],
        limit: @list_limit
      )
      |> all_with_use()

    states = states_for(agents, scope, has_work?: false)
    Enum.map(agents, &{&1, Map.fetch!(states, &1.id)})
  end

  def list_sidebar_agents(_scope), do: []

  @doc """
  The live state of each agent in `agents`, keyed by agent id:
  `:working` (started work request), `:queued` (queued request, none started),
  `:asking` (question waiting on someone), `:idle` (token used before), or
  `:not_connected` (token never used). Priority is in that order.
  """
  def states_for(agents, scope, opts \\ [])
  def states_for([], _scope, _opts), do: %{}

  def states_for(agents, %Scope{member: %Member{id: me}}, opts) when is_list(agents) do
    ids = Enum.map(agents, & &1.id)

    work_counts =
      from(r in Request,
        where: r.agent_id in ^ids and r.status in ["started", "queued"],
        group_by: [r.agent_id, r.status],
        select: {r.agent_id, r.status, count(r.id)}
      )
      |> Repo.all()
      |> Map.new(fn {agent_id, status, count} -> {{agent_id, status}, count} end)

    asking =
      from(q in Question,
        join: m in Member,
        on: m.id == q.asked_id,
        where: q.agent_id in ^ids and q.status == "waiting",
        order_by: [asc: q.id],
        select: {q.agent_id, m.name}
      )
      |> Repo.all()
      |> Enum.reduce(%{}, fn {agent_id, name}, acc -> Map.put_new(acc, agent_id, name) end)

    has_work =
      if Keyword.get(opts, :has_work?, true) do
        from(r in Request,
          join: a in Member,
          on: a.id == r.agent_id,
          where: r.agent_id in ^ids and (r.requester_id == ^me or a.owner_id == ^me),
          distinct: true,
          select: r.agent_id
        )
        |> Repo.all()
        |> MapSet.new()
      else
        MapSet.new()
      end

    Map.new(agents, fn agent ->
      started = Map.get(work_counts, {agent.id, "started"}, 0)
      queued = Map.get(work_counts, {agent.id, "queued"}, 0)
      asking_name = Map.get(asking, agent.id)

      kind =
        cond do
          started > 0 -> :working
          queued > 0 -> :queued
          not is_nil(asking_name) -> :asking
          not is_nil(agent.last_used_at) -> :idle
          true -> :not_connected
        end

      {agent.id,
       %{
         kind: kind,
         started_count: started,
         queued_count: queued,
         asking_name: asking_name,
         has_work?: MapSet.member?(has_work, agent.id),
         last_used_at: agent.last_used_at
       }}
    end)
  end

  @doc """
  Connector summary for each owner id: `%{count: integer, latest: Connector.t() | nil}`
  where `latest` is the connector with the most recent `last_seen_at`.
  """
  def owner_connectors_by_ids([]), do: %{}

  def owner_connectors_by_ids(owner_ids) when is_list(owner_ids) do
    ids = Enum.uniq(owner_ids)

    connectors =
      from(c in Connector,
        where: c.member_id in ^ids,
        order_by: [desc_nulls_last: c.last_seen_at, desc: c.id]
      )
      |> Repo.all()
      |> Enum.group_by(& &1.member_id)

    Map.new(ids, fn id ->
      list = Map.get(connectors, id, [])
      latest = Enum.find(list, &(not is_nil(&1.last_seen_at)))
      {id, %{count: length(list), latest: latest}}
    end)
  end

  @doc """
  An agent the acting person may see on the agents page: their own, or for
  the owner of the install, anyone's. `{:ok, agent}` with its owner and
  `last_used_at`, else `{:error, :not_found}`.
  """
  def get_agent(scope, id) do
    with {:ok, agent} <- fetch(id),
         true <- (acting_person?(scope) and may_oversee?(scope, agent)) || {:error, :not_found} do
      [agent] = all_with_use(from(a in Member, where: a.id == ^agent.id, preload: :owner))
      {:ok, agent}
    end
  end

  @doc "True when the acting person owns the agent."
  def own?(%Scope{member: %Member{id: me}}, %Member{owner_id: owner_id}), do: me == owner_id
  def own?(_scope, _agent), do: false

  ## The owner's changes

  @doc "Renames one of the acting person's own active agents."
  def rename_agent(scope, id, attrs) do
    with {:ok, agent} <- own_active(scope, id),
         {:ok, agent} <- agent |> Member.agent_changeset(attrs) |> Repo.update() do
      announce_changed(agent.owner_id)
      {:ok, Repo.preload(agent, :owner, force: true)}
    end
  end

  @doc "Replace only the primary token, preserving the original single-token operation."
  def new_token(scope, id), do: issue_token(scope, id, "primary", :replace)

  @doc "Add a named token without interrupting any other token."
  def add_token(scope, id, name) when is_binary(name) do
    name = String.trim(name)

    if String.length(name) in 1..64 and not String.match?(name, ~r/[[:cntrl:]]/u),
      do: issue_token(scope, id, name, :add),
      else: {:error, :invalid_name}
  end

  def add_token(_, _, _), do: {:error, :invalid_name}

  # A room alert endpoint's agent posts only through its endpoint
  # (`Techat.RoomAlerts`), so it is never given a token of its own.
  defp issue_token(scope, id, name, mode) do
    with {:ok, agent} <- own_active(scope, id),
         true <- not alert_agent?(agent.id) || {:error, :not_found},
         :ok <- Techat.Chat.ActionLimiter.hit(:agent, scope.member.id) do
      Repo.transact(fn ->
        if mode == :replace do
          Repo.delete_all(from t in agent_tokens(agent.id), where: t.name == ^name)
        end

        {token, record} = AgentToken.build(agent, name)

        case Repo.insert(record, on_conflict: :nothing) do
          {:ok, %{id: nil}} -> {:error, :name_taken}
          {:ok, _} -> {:ok, token}
        end
      end)
    end
  end

  @doc "Active token metadata for the agent's owner, without hashes."
  def list_tokens(scope, id) do
    with {:ok, agent} <- own_active(scope, id) do
      tokens =
        Repo.all(
          from t in agent_tokens(agent.id),
            order_by: t.id,
            select: %{id: t.id, name: t.name, last_used_at: t.used_at}
        )

      {:ok, tokens}
    end
  end

  @doc "Revoke one token by id, leaving the agent and its other tokens active."
  def revoke_token(scope, id, token_id) do
    with {:ok, agent} <- own_active(scope, id),
         {:ok, token_id} <- Techat.Accounts.parse_id(token_id) do
      case Repo.delete_all(from t in agent_tokens(agent.id), where: t.id == ^token_id) do
        {1, _} -> :ok
        {0, _} -> {:error, :not_found}
      end
    end
  end

  @doc """
  Revokes an agent: its owner may, and so may the owner of the install. It
  is deactivated (its messages stay, with its badge), all its tokens are deleted
  at once, and its waiting questions are withdrawn. Revoking twice is
  harmless.
  """
  def revoke_agent(scope, id) do
    with {:ok, agent} <- fetch(id),
         true <- (acting_person?(scope) and may_oversee?(scope, agent)) || {:error, :not_found} do
      now = DateTime.utc_now(:second)

      {:ok, withdrawn} =
        Repo.transact(fn ->
          Repo.update_all(
            from(a in Member, where: a.id == ^agent.id and is_nil(a.deactivated_at)),
            set: [deactivated_at: now, updated_at: now]
          )

          delete_tokens(agent.id)
          {:ok, Techat.Questions.withdraw_all(agent.id)}
        end)

      Techat.Questions.announce(withdrawn)
      Techat.Work.recheck(:agent_id, agent.id)
      announce_changed(agent.owner_id)
      get_agent(scope, agent.id)
    end
  end

  ## Rooms

  @doc """
  The rooms an agent is in, by name, for its settings page: all of them for
  its owner, and for the install's owner only those they may read
  themselves. Empty for anyone else.
  """
  def list_agent_rooms(scope, %Member{kind: "agent"} = agent) do
    rooms =
      from(r in Room,
        join: m in Membership,
        on: m.room_id == r.id and m.member_id == ^agent.id,
        order_by: [asc: fragment("lower(?)", r.name), asc: r.id],
        limit: @list_limit
      )

    cond do
      not acting_person?(scope) -> []
      own?(scope, agent) -> Repo.all(rooms)
      Admin.owner?(scope) -> Repo.all(where(rooms, [r], r.id in subquery(readable_ids(scope))))
      true -> []
    end
  end

  def list_agent_rooms(_scope, _agent), do: []

  defp readable_ids(scope), do: from(r in Access.readable_rooms(scope), select: r.id)

  @doc """
  Adds an active agent to a room. Only the agent's own owner may, and only
  to a room they are in themselves that is open or private (never a direct
  message) and not archived. `Techat.Chat.Memberships.insert_membership/2`
  checks again, under the write lock, that the owner is in the room: an
  agent is a member of a room only while its owner is. Adding twice is
  harmless.
  """
  def add_to_room(scope, agent_id, room_id) do
    with true <- acting_person?(scope) || {:error, :not_found},
         {:ok, agent} <- fetch(agent_id),
         true <- own?(scope, agent) || {:error, :not_found},
         true <- Member.active?(agent) || {:error, :not_found},
         {:ok, room} <- Techat.Chat.get_room_by_id(scope, room_id),
         true <- not Room.direct?(room) || {:error, :not_found},
         :ok <- Access.check_post(scope, room),
         :ok <- Techat.Chat.Memberships.insert_membership(room.id, agent.id) do
      Events.to_room(room.id, {:room_updated, room})
      {:ok, room}
    end
  end

  @doc """
  Takes an agent out of a room. Its owner can always, from any room it is
  in, even one they can no longer read; the install's owner can from a room
  they may read. It can no longer read or post there, its messages stay,
  and its questions waiting there are withdrawn.
  """
  def remove_from_room(scope, agent_id, room_id) do
    with true <- acting_person?(scope) || {:error, :not_found},
         {:ok, agent} <- fetch(agent_id),
         {:ok, room} <- removable_room(scope, agent, room_id) do
      {:ok, withdrawn} =
        Repo.transact(fn ->
          Repo.delete_all(
            from(m in Membership, where: m.room_id == ^room.id and m.member_id == ^agent.id)
          )

          {:ok,
           Techat.Questions.withdraw_for(
             [agent_ids: [agent.id], room_id: room.id],
             "agent_removed"
           )}
        end)

      Techat.Questions.announce(withdrawn)
      Events.to_room(room.id, {:room_updated, room})
      Techat.Work.recheck(:agent_id, agent.id)
      {:ok, room}
    end
  end

  defp removable_room(scope, agent, room_id) do
    cond do
      own?(scope, agent) ->
        with {:ok, id} <- Techat.Accounts.parse_id(room_id),
             %Room{} = room <- Repo.get(Room, id) || {:error, :not_found},
             do: {:ok, room}

      Admin.owner?(scope) ->
        Techat.Chat.get_room_by_id(scope, room_id)

      true ->
        {:error, :not_found}
    end
  end

  ## Tokens

  @doc """
  The agent holding a bearer token, as `{:ok, %{agent: agent, token_id: id}}`
  with the agent's owner, or `:error` for anything else: not a token, an
  unknown one, a revoked agent's, or an agent whose owner is deactivated.
  Marks the token used, at most once a minute.
  """
  def authenticate(token) do
    with {:ok, hash} <- AgentToken.hash_token(token),
         # Found by its hash; see `AgentToken` for why no other compare.
         {%MemberToken{} = record, %Member{} = agent} <- Repo.one(AgentToken.lookup(hash)),
         true <- Access.active?(Scope.for_member(agent)) do
      AgentToken.touch(record)
      if is_nil(record.used_at), do: announce_changed(agent.owner_id)
      {:ok, %{agent: Repo.preload(agent, :owner), token_id: record.id}}
    else
      _ -> :error
    end
  end

  ## Helpers

  defp announce_changed(owner_id) when is_integer(owner_id) do
    Phoenix.PubSub.broadcast(Techat.PubSub, Events.member_topic(owner_id), :agents_changed)
    Techat.Accounts.GettingStarted.changed(owner_id)
  end

  defp announce_changed(_), do: :ok

  defp delete_tokens(agent_id), do: Repo.delete_all(agent_tokens(agent_id))

  defp alert_agent?(agent_id),
    do: Repo.exists?(from(h in Techat.RoomAlerts.Hook, where: h.agent_id == ^agent_id))

  defp agent_tokens(agent_id) do
    from(t in MemberToken, where: t.member_id == ^agent_id and t.context == "agent")
  end

  defp own_active(scope, id) do
    with true <- acting_person?(scope) || {:error, :not_found},
         {:ok, agent} <- fetch(id),
         true <- own?(scope, agent) || {:error, :not_found},
         true <- Member.active?(agent) || {:error, :not_found} do
      {:ok, agent}
    end
  end

  # The agent's owner, or the owner of the install.
  defp may_oversee?(scope, agent), do: own?(scope, agent) or Admin.owner?(scope)

  # An active person who is not a guest, as the database has it now: a
  # guest owns no agents and sees nobody's.
  defp acting_person?(scope), do: Access.full_member?(scope)

  defp fetch(id) do
    with {:ok, id} <- Techat.Accounts.parse_id(id) do
      case Repo.get(Member, id) do
        %Member{kind: "agent"} = agent -> {:ok, agent}
        _ -> {:error, :not_found}
      end
    end
  end
end
