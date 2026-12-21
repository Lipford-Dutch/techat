defmodule Techat.Work.Starters do
  @moduledoc """
  An agent's allow-list: the members besides its owner who may ask it to
  start work. Only the agent's owner sees and changes it. Taking someone
  off cancels their open requests for that agent, with the reason.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}
  alias Techat.Chat.Access
  alias Techat.Work.{Request, Requests, Starter}

  @doc "The people allowed to start the acting person's agent, by name; empty for anyone else."
  def list_starters(scope, %Member{kind: "agent"} = agent) do
    if owner?(scope, agent) do
      from(m in Member,
        join: s in Starter,
        on: s.member_id == m.id and s.agent_id == ^agent.id,
        order_by: [asc: fragment("lower(?)", m.name), asc: m.id]
      )
      |> Repo.all()
    else
      []
    end
  end

  def list_starters(_scope, _agent), do: []

  @doc "The active people the owner could add to the agent's allow-list."
  def starter_choices(scope, %Member{kind: "agent"} = agent) do
    if owner?(scope, agent) do
      from(m in Member,
        as: :member,
        where: m.kind == "person" and is_nil(m.deactivated_at) and m.id != ^agent.owner_id,
        where: m.role != "guest",
        where:
          not exists(
            from(s in Starter,
              where: s.agent_id == ^agent.id and s.member_id == parent_as(:member).id
            )
          ),
        order_by: [asc: fragment("lower(?)", m.name), asc: m.id],
        limit: 500
      )
      |> Repo.all()
    else
      []
    end
  end

  def starter_choices(_scope, _agent), do: []

  @doc "Allows an active person to start the acting person's agent. Allowing twice is harmless."
  def allow(scope, agent_id, member_id) do
    with {:ok, agent} <- own_active_agent(scope, agent_id),
         {:ok, member_id} <- Techat.Accounts.parse_id(member_id),
         %Member{kind: "person", deactivated_at: nil} = member <-
           Repo.get(Member, member_id) || {:error, :not_found},
         # A guest never starts an agent, so is never on an allow-list.
         true <- member.role != "guest" || {:error, :not_found},
         true <- member.id != agent.owner_id || {:error, :not_found},
         {:ok, _} <- Repo.transact(fn -> insert_starter(agent, member.id) end) do
      {:ok, member}
    else
      %Member{} -> {:error, :not_found}
      error -> error
    end
  end

  # Checked again under the write lock: a person made a guest a moment ago
  # is never put on the list (`Techat.Accounts.Admin.make_guest/3` empties it).
  defp insert_starter(agent, member_id) do
    if Repo.exists?(from(m in Member, where: m.id == ^member_id and m.role != "guest")) do
      Repo.insert_all(
        Starter,
        [%{agent_id: agent.id, member_id: member_id, inserted_at: DateTime.utc_now(:second)}],
        on_conflict: :nothing
      )

      {:ok, :allowed}
    else
      {:error, :not_found}
    end
  end

  @doc """
  Takes a member off the agent's allow-list. Their open requests for the
  agent are cancelled with "whoever asked may no longer start its agent".
  """
  def remove(scope, agent_id, member_id) do
    with {:ok, agent} <- own_agent(scope, agent_id),
         {:ok, member_id} <- Techat.Accounts.parse_id(member_id) do
      Repo.delete_all(
        from(s in Starter, where: s.agent_id == ^agent.id and s.member_id == ^member_id)
      )

      Requests.recheck(
        from(r in Request, where: r.agent_id == ^agent.id and r.requester_id == ^member_id)
      )

      :ok
    end
  end

  defp own_active_agent(scope, id) do
    with {:ok, agent} <- own_agent(scope, id),
         true <- Member.active?(agent) || {:error, :not_found} do
      {:ok, agent}
    end
  end

  defp own_agent(scope, id) do
    with {:ok, id} <- Techat.Accounts.parse_id(id),
         %Member{kind: "agent"} = agent <- Repo.get(Member, id) || {:error, :not_found},
         true <- owner?(scope, agent) || {:error, :not_found} do
      {:ok, agent}
    else
      %Member{} -> {:error, :not_found}
      error -> error
    end
  end

  defp owner?(%Scope{member: %Member{id: me}} = scope, %Member{owner_id: owner_id}),
    do: me == owner_id and Access.full_member?(scope)

  defp owner?(_scope, _agent), do: false
end
