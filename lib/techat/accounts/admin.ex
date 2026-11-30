defmodule Techat.Accounts.Admin do
  @moduledoc """
  The owner's actions on other members: list them, deactivate and reactivate
  them, and make a one-time password reset link. Every function checks that
  the acting member is an active owner and answers `{:error, :not_found}`
  otherwise, so a member who is not the owner learns nothing.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts
  alias Techat.Accounts.{Member, MemberToken, Scope}

  @page_size 50

  @doc "How many members one page lists."
  def page_size, do: @page_size

  @doc """
  True when the acting member is an active owner, as the database has it now
  (a LiveView's copy of the member may be older).
  """
  def owner?(%Scope{member: %Member{id: id}}) do
    Repo.exists?(
      from(m in Member, where: m.id == ^id and m.role == "owner" and is_nil(m.deactivated_at))
    )
  end

  def owner?(_), do: false

  @doc """
  One page of people, by name, as `{:ok, members, more?}`. Pages start at
  1. Agents are listed on the agents page (`Techat.Accounts.Agents`).
  """
  def list_members(scope, page \\ 1) when is_integer(page) and page > 0 do
    if owner?(scope) do
      members =
        from(m in Member,
          where: m.kind == "person",
          order_by: [asc: m.name, asc: m.id],
          limit: ^(@page_size + 1),
          offset: ^((page - 1) * @page_size)
        )
        |> Repo.all()

      {:ok, Enum.take(members, @page_size), length(members) > @page_size}
    else
      {:error, :not_found}
    end
  end

  @doc """
  Deactivates a member: they cannot sign in and their sessions end at once.
  Questions waiting on them, and those their agents asked, are withdrawn.
  Their record stays, because messages point at it. The owner cannot
  deactivate themselves, and the last active owner is never deactivated, even
  when two requests arrive at once: the rule is checked inside the update.
  """
  def deactivate_member(scope, id) do
    with true <- owner?(scope) || {:error, :not_found},
         {:ok, member} <- fetch(id),
         true <- member.id != scope.member.id || {:error, :self} do
      now = DateTime.utc_now(:second)

      result =
        Repo.transact(fn ->
          query =
            from(m in Member,
              where: m.id == ^member.id and is_nil(m.deactivated_at),
              where:
                m.role != "owner" or
                  fragment(
                    "(SELECT count(*) FROM members AS o WHERE o.role = 'owner' AND o.deactivated_at IS NULL AND o.id != ?) > 0",
                    ^member.id
                  )
            )

          # Checked again inside the transaction, so the check and the update
          # see the same database.
          with true <- owner?(scope) || {:error, :not_found} do
            case Repo.update_all(query, set: [deactivated_at: now, updated_at: now]) do
              {1, _} ->
                delete_reset_tokens(member.id)
                {:ok, {Accounts.end_sessions(member.id), withdraw_questions(member.id)}}

              {0, _} ->
                if active?(member.id), do: {:error, :last_owner}, else: {:ok, {[], []}}
            end
          end
        end)

      with {:ok, {tokens, withdrawn}} <- result do
        Accounts.disconnect(tokens)
        Techat.Questions.announce(withdrawn)
        # Their requests, and work for their agents, stop; a connector of
        # theirs waiting for work stops waiting.
        Techat.Work.recheck_all()
        Techat.Work.Events.connectors_changed(member.id)
        {:ok, Repo.get!(Member, member.id)}
      end
    end
  end

  # Questions waiting on the person, and those their agents asked (an agent
  # of a deactivated owner can no longer act), are withdrawn.
  defp withdraw_questions(member_id) do
    agents = Repo.all(from(a in Member, where: a.owner_id == ^member_id, select: a.id))

    Techat.Questions.withdraw_for([asked_id: member_id], "asked_deactivated") ++
      Techat.Questions.withdraw_for([agent_ids: agents], "owner_deactivated")
  end

  @doc "Lets a deactivated member sign in again."
  def reactivate_member(scope, id) do
    with true <- owner?(scope) || {:error, :not_found},
         {:ok, member} <- fetch(id) do
      member |> Ecto.Changeset.change(deactivated_at: nil) |> Repo.update()
    end
  end

  @doc """
  Makes a one-time password reset link token for an active member, valid for
  24 hours. Earlier unused links for that member stop working. Returns the
  token to show once; only its hash is stored.
  """
  def create_reset_token(scope, id) do
    with true <- owner?(scope) || {:error, :not_found},
         {:ok, member} <- fetch(id),
         true <- Member.active?(member) || {:error, :deactivated} do
      {encoded, record} = MemberToken.build_reset_token(member)

      Repo.transact(fn ->
        delete_reset_tokens(member.id)
        Repo.insert!(record)
        {:ok, encoded}
      end)
    end
  end

  # A reset link made before a deactivation must not work after a reactivation.
  defp delete_reset_tokens(member_id) do
    Repo.delete_all(
      from(t in MemberToken, where: t.member_id == ^member_id and t.context == "reset_password")
    )
  end

  defp active?(id),
    do: Repo.exists?(from(m in Member, where: m.id == ^id and is_nil(m.deactivated_at)))

  defp fetch(id) do
    with {:ok, id} <- Accounts.parse_id(id) do
      case Repo.get(Member, id) do
        %Member{kind: "person"} = member -> {:ok, member}
        _ -> {:error, :not_found}
      end
    end
  end
end
