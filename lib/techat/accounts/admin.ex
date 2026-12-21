defmodule Techat.Accounts.Admin do
  @moduledoc """
  An owner's actions on other members: list them, deactivate and reactivate
  them, make them owners or members, and make a one-time password reset
  link. Every function checks that the acting member is an active owner and
  answers `{:error, :not_found}` otherwise, so a member who is not an owner
  learns nothing.

  The operator at the terminal (`Techat.Release`, `techatctl`) acts as
  `:operator`: the shell is the authority, so no owner is needed, which is
  how an owner who forgot their password gets back in.

  An install always keeps one active owner. Every change that could take
  the last one away (deactivating an owner, taking the role from one) is a
  single conditional `UPDATE` that counts the other active owners in the
  same statement, so two owners acting on each other at the same moment
  cannot leave none: SQLite runs one writer at a time.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts
  alias Techat.Accounts.{Member, MemberToken, PersonalToken, Scope}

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

  @doc "How many active owners the install has."
  def active_owner_count do
    Repo.aggregate(
      from(m in Member, where: m.role == "owner" and is_nil(m.deactivated_at)),
      :count
    )
  end

  # Who may act: an active owner, or the operator at the terminal.
  defp allowed?(:operator), do: true
  defp allowed?(scope), do: owner?(scope)

  # True when the actor is the member with `id` (the operator never is).
  defp self?(%Scope{member: %Member{id: me}}, id), do: me == id
  defp self?(_actor, _id), do: false

  @doc """
  The PubSub topic told when a member stops being an owner. The owner pages
  (`/members`, `/admin`) listen on it and close at once
  (`TechatWeb.MemberAuth`).
  """
  def role_topic(member_id), do: "member_role:#{member_id}"

  # `UPDATE` condition: the member is not an active owner, or another
  # active owner remains.
  defp keeps_an_owner(query, member_id) do
    where(
      query,
      [m],
      m.role != "owner" or not is_nil(m.deactivated_at) or
        fragment(
          "(SELECT count(*) FROM members AS o WHERE o.role = 'owner' AND o.deactivated_at IS NULL AND o.id != ?) > 0",
          ^member_id
        )
    )
  end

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
  Their personal access tokens and connectors are revoked (they make new
  ones after a reactivation); their agents' tokens stop working while they
  are deactivated. Questions waiting on them, and those their agents asked,
  are withdrawn. Their record stays, because messages point at it. An owner
  cannot deactivate themselves, and the last active owner is never
  deactivated, even when two requests arrive at once: the rule is checked
  inside the update.
  """
  def deactivate_member(actor, id) do
    with true <- allowed?(actor) || {:error, :not_found},
         {:ok, member} <- fetch(id),
         true <- not self?(actor, member.id) || {:error, :self} do
      now = DateTime.utc_now(:second)

      result =
        Repo.transact(fn ->
          query =
            from(m in Member, where: m.id == ^member.id and is_nil(m.deactivated_at))
            |> keeps_an_owner(member.id)

          # Checked again inside the transaction, so the check and the update
          # see the same database.
          with true <- allowed?(actor) || {:error, :not_found} do
            case Repo.update_all(query, set: [deactivated_at: now, updated_at: now]) do
              {1, _} ->
                delete_reset_tokens(member.id)
                revoke_machine_access(member.id)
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

  # What a person could do by machine: personal access tokens and
  # connectors. Deleted, as revoking one on the profile does, so a
  # reactivation does not quietly bring them back.
  defp revoke_machine_access(member_id) do
    Repo.delete_all(from(t in PersonalToken, where: t.member_id == ^member_id))
    Repo.delete_all(from(c in Techat.Work.Connector, where: c.member_id == ^member_id))
  end

  # Questions waiting on the person, and those their agents asked (an agent
  # of a deactivated owner can no longer act), are withdrawn.
  defp withdraw_questions(member_id) do
    agents = Repo.all(from(a in Member, where: a.owner_id == ^member_id, select: a.id))

    Techat.Questions.withdraw_for([asked_id: member_id], "asked_deactivated") ++
      Techat.Questions.withdraw_for([agent_ids: agents], "owner_deactivated")
  end

  @doc """
  Lets a deactivated member sign in again. Their agents' tokens work again;
  their personal access tokens, connectors and reset links do not come
  back, and questions withdrawn when they were deactivated stay withdrawn.
  """
  def reactivate_member(actor, id) do
    with true <- allowed?(actor) || {:error, :not_found},
         {:ok, member} <- fetch(id) do
      member |> Ecto.Changeset.change(deactivated_at: nil) |> Repo.update()
    end
  end

  @doc """
  Makes an active member an owner: they can invite and deactivate people,
  manage connections and make others owners. Already an owner is fine.
  `{:error, :deactivated}` for a deactivated member.
  """
  def make_owner(actor, id) do
    with true <- allowed?(actor) || {:error, :not_found},
         {:ok, member} <- fetch(id) do
      now = DateTime.utc_now(:second)

      Repo.transact(fn ->
        with true <- allowed?(actor) || {:error, :not_found} do
          case Repo.update_all(
                 from(m in Member, where: m.id == ^member.id and is_nil(m.deactivated_at)),
                 set: [role: "owner", updated_at: now]
               ) do
            {1, _} -> {:ok, Repo.get!(Member, member.id)}
            {0, _} -> {:error, :deactivated}
          end
        end
      end)
    end
  end

  @doc """
  Takes the owner role from a member, who becomes a plain member; an owner
  may take it from themself. Never from the last active owner
  (`{:error, :last_owner}`), even when two owners do this to each other at
  the same moment: the rule is checked inside the update. Their personal
  access tokens lose `admin`, and their open owner pages close at once.
  """
  def remove_owner(actor, id) do
    with true <- allowed?(actor) || {:error, :not_found},
         {:ok, member} <- fetch(id) do
      now = DateTime.utc_now(:second)

      result =
        Repo.transact(fn ->
          query =
            from(m in Member, where: m.id == ^member.id and m.role == "owner")
            |> keeps_an_owner(member.id)

          with true <- allowed?(actor) || {:error, :not_found} do
            case Repo.update_all(query, set: [role: "member", updated_at: now]) do
              {1, _} ->
                drop_admin_scope(member.id)
                {:ok, :changed}

              {0, _} ->
                if Repo.get!(Member, member.id).role == "owner",
                  do: {:error, :last_owner},
                  else: {:ok, :unchanged}
            end
          end
        end)

      with {:ok, changed} <- result do
        if changed == :changed do
          Phoenix.PubSub.broadcast(Techat.PubSub, role_topic(member.id), :owner_removed)
        end

        {:ok, Repo.get!(Member, member.id)}
      end
    end
  end

  # A token's `admin` already stops working once its person is not an owner
  # (`PersonalTokens.authenticate/1`); it is also taken off the token, so
  # making them an owner again does not quietly give it back.
  defp drop_admin_scope(member_id) do
    from(t in PersonalToken, where: t.member_id == ^member_id)
    |> Repo.all()
    |> Enum.filter(&("admin" in &1.scopes))
    |> Enum.each(fn token ->
      token |> Ecto.Changeset.change(scopes: List.delete(token.scopes, "admin")) |> Repo.update!()
    end)
  end

  @doc """
  Makes a one-time password reset link token for an active member, valid for
  24 hours. The operator may make one for any active person, an owner
  included. Earlier unused links for that member stop working. Returns the
  token to show once; only its hash is stored.
  """
  def create_reset_token(actor, id) do
    with true <- allowed?(actor) || {:error, :not_found},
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
