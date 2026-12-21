defmodule Techat.Accounts.Admin do
  @moduledoc """
  An owner's actions on other members: list them, deactivate and reactivate
  them, make them owners, members or guests, and make a one-time password reset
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

  # Who may act: an active owner at the keyboard (never through a personal
  # access token, whatever its scopes), or the operator at the terminal.
  defp allowed?(:operator), do: true
  defp allowed?(%Scope{token_scopes: nil} = scope), do: owner?(scope)
  defp allowed?(_scope), do: false

  # True when the actor is the member with `id` (the operator never is).
  defp self?(%Scope{member: %Member{id: me}}, id), do: me == id
  defp self?(_actor, _id), do: false

  @doc """
  The PubSub topic told `:access_changed` when what a member may do may have
  changed: deactivated, reactivated, made or no longer an owner, or made a
  guest or a member. Every signed-in page listens on it
  (`TechatWeb.MemberAuth`): a page whose member is signed out goes to
  sign-in, an owner page whose member is no longer an owner closes, and a
  guest's page for something a guest may not see closes. Told here for a change made in this server,
  and by `Techat.Accounts.AccessWatch` for one made by another process
  (`techatctl`), within its interval.
  """
  def access_topic(member_id), do: "member_access:#{member_id}"

  @doc false
  def announce_access_change(member_id),
    do: Phoenix.PubSub.broadcast(Techat.PubSub, access_topic(member_id), :access_changed)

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
    if scope != :operator and allowed?(scope) do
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
                rooms = pass_on_alert_endpoints(actor, member.id)

                {:ok, {Accounts.end_sessions(member.id), withdraw_questions(member.id), rooms}}

              {0, _} ->
                if active?(member.id), do: {:error, :last_owner}, else: {:ok, {[], [], []}}
            end
          end
        end)

      with {:ok, {tokens, withdrawn, rooms}} <- result do
        Accounts.disconnect(tokens)
        announce_access_change(member.id)
        announce_rooms(rooms)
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
      with {:ok, member} <-
             member |> Ecto.Changeset.change(deactivated_at: nil) |> Repo.update() do
        announce_access_change(member.id)
        {:ok, member}
      end
    end
  end

  @doc """
  Makes an active member an owner: they can invite and deactivate people,
  manage connections and make others owners. Already an owner is fine.
  `{:error, :deactivated}` for a deactivated member, `{:error, :guest}` for
  a guest (make them a member first).
  """
  def make_owner(actor, id) do
    with true <- allowed?(actor) || {:error, :not_found},
         {:ok, member} <- fetch(id) do
      now = DateTime.utc_now(:second)

      Repo.transact(fn ->
        with true <- allowed?(actor) || {:error, :not_found} do
          case Repo.update_all(
                 from(m in Member,
                   where: m.id == ^member.id and is_nil(m.deactivated_at) and m.role != "guest"
                 ),
                 set: [role: "owner", updated_at: now]
               ) do
            {1, _} ->
              {:ok, Repo.get!(Member, member.id)}

            {0, _} ->
              if Repo.get!(Member, member.id).role == "guest",
                do: {:error, :guest},
                else: {:error, :deactivated}
          end
        end
      end)
      |> tap(fn
        {:ok, _} -> announce_access_change(member.id)
        _ -> :ok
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
                {:ok, {:changed, pass_on_alert_endpoints(actor, member.id)}}

              {0, _} ->
                if Repo.get!(Member, member.id).role == "owner",
                  do: {:error, :last_owner},
                  else: {:ok, {:unchanged, []}}
            end
          end
        end)

      with {:ok, {changed, rooms}} <- result do
        if changed == :changed, do: announce_access_change(member.id)
        announce_rooms(rooms)
        {:ok, Repo.get!(Member, member.id)}
      end
    end
  end

  @doc """
  The rooms an owner may take a person out of when making them a guest:
  the open and private rooms the person is in that the actor may read
  (the operator, any), by name.
  """
  def guest_room_choices(actor, id) do
    with true <- allowed?(actor) || {:error, :not_found},
         {:ok, member} <- fetch(id) do
      {:ok, Repo.all(rooms_of(actor, member.id))}
    end
  end

  defp rooms_of(actor, member_id) do
    rooms =
      from(r in Techat.Chat.Room,
        join: ms in Techat.Chat.Membership,
        on: ms.room_id == r.id and ms.member_id == ^member_id,
        where: r.kind != "direct",
        order_by: [asc: fragment("lower(?)", r.name), asc: r.id]
      )

    case actor do
      :operator ->
        rooms

      scope ->
        readable = from(r in Techat.Chat.Access.readable_rooms(scope), select: r.id)
        where(rooms, [r], r.id in subquery(readable))
    end
  end

  @doc """
  Makes a member a guest: from then on they see only the rooms they are in
  and their direct messages, and can no longer browse, join or create rooms,
  add people, pin, own agents, make tokens or ask an agent to start. They
  leave the rooms in `leave_room_ids` (of `guest_room_choices/2`) and stay
  in the rest; questions waiting on them in a room they leave are
  withdrawn. Their personal access tokens and connectors are revoked, and
  they come off every agent's allow-list. Already a guest is fine.
  `{:error, :owner}` for an owner (take the role first), `{:error,
  :has_agents}` while they own an active agent (revoke it first: a guest
  owns no agents). Their open pages close or recheck at once.
  """
  def make_guest(actor, id, leave_room_ids \\ []) when is_list(leave_room_ids) do
    with true <- allowed?(actor) || {:error, :not_found},
         {:ok, member} <- fetch(id) do
      now = DateTime.utc_now(:second)

      result =
        Repo.transact(fn ->
          active_agents =
            from(a in Member,
              where: a.owner_id == ^member.id and a.kind == "agent",
              where: is_nil(a.deactivated_at)
            )

          with true <- allowed?(actor) || {:error, :not_found},
               true <- not Repo.exists?(active_agents) || {:error, :has_agents} do
            case Repo.update_all(
                   from(m in Member, where: m.id == ^member.id and m.role == "member"),
                   set: [role: "guest", updated_at: now]
                 ) do
              {1, _} ->
                left = leave_rooms(actor, member.id, leave_room_ids)
                revoke_machine_access(member.id)
                Repo.delete_all(from(s in Techat.Work.Starter, where: s.member_id == ^member.id))
                {:ok, {:changed, left}}

              {0, _} ->
                case Repo.get!(Member, member.id).role do
                  "guest" -> {:ok, {:unchanged, {[], []}}}
                  _owner -> {:error, :owner}
                end
            end
          end
        end)

      with {:ok, {changed, {rooms, withdrawn}}} <- result do
        if changed == :changed do
          announce_access_change(member.id)
          Techat.Chat.Events.rooms_changed(member.id)

          for room_id <- rooms,
              do: Techat.Chat.Events.to_room(room_id, {:member_left, member.id})

          Techat.Questions.announce(withdrawn)
          Techat.Work.recheck_all()
          Techat.Work.Events.connectors_changed(member.id)
        end

        {:ok, Repo.get!(Member, member.id)}
      end
    end
  end

  # Takes the person out of the chosen rooms they are in (only rooms the
  # actor could offer), withdrawing questions waiting on them there.
  defp leave_rooms(_actor, _member_id, []), do: {[], []}

  defp leave_rooms(actor, member_id, room_ids) do
    ids =
      Enum.flat_map(room_ids, fn id ->
        case Accounts.parse_id(id) do
          {:ok, id} -> [id]
          _ -> []
        end
      end)

    rooms = Repo.all(from(r in rooms_of(actor, member_id), where: r.id in ^ids, select: r.id))

    Repo.delete_all(
      from(m in Techat.Chat.Membership, where: m.member_id == ^member_id and m.room_id in ^rooms)
    )

    withdrawn =
      Enum.flat_map(rooms, fn room_id ->
        Techat.Questions.withdraw_for([asked_id: member_id, room_id: room_id], "asked_left")
      end)

    {rooms, withdrawn}
  end

  @doc """
  Makes a guest a member: they can see and join open rooms again, create
  rooms, add agents and make tokens. Already a member or an owner is fine.
  """
  def make_member(actor, id) do
    with true <- allowed?(actor) || {:error, :not_found},
         {:ok, member} <- fetch(id) do
      now = DateTime.utc_now(:second)

      Repo.transact(fn ->
        with true <- allowed?(actor) || {:error, :not_found} do
          {count, _} =
            Repo.update_all(
              from(m in Member, where: m.id == ^member.id and m.role == "guest"),
              set: [role: "member", updated_at: now]
            )

          {:ok, count}
        end
      end)
      |> case do
        {:ok, count} ->
          if count == 1 do
            announce_access_change(member.id)
            Techat.Chat.Events.rooms_changed(member.id)
          end

          {:ok, Repo.get!(Member, member.id)}

        error ->
          error
      end
    end
  end

  # A token's `admin` already stops working once its person is not an owner
  # (`PersonalTokens.authenticate/1`); it is also taken off the token, so
  # making them an owner again does not quietly give it back. A token that
  # had only `admin` would be left with nothing, so it is revoked.
  defp drop_admin_scope(member_id) do
    from(t in PersonalToken, where: t.member_id == ^member_id)
    |> Repo.all()
    |> Enum.filter(&("admin" in &1.scopes))
    |> Enum.each(fn token ->
      case List.delete(token.scopes, "admin") do
        [] -> Repo.delete!(token)
        scopes -> token |> Ecto.Changeset.change(scopes: scopes) |> Repo.update!()
      end
    end)
  end

  # Room alert endpoints are the install's, not their maker's: each posts as
  # an agent owned by an owner (`Techat.RoomAlerts`). When that owner stops
  # being one or is deactivated, the endpoints pass, in the same
  # transaction, to the owner who acted or, from the terminal (or when an
  # owner takes the role from themself), to the longest-standing other
  # active owner. An agent is in a room only while its owner is, so when
  # the new owner is not in the endpoint's room the agent leaves it and
  # `/admin` shows the endpoint as broken and why. Returns the rooms whose
  # members changed.
  defp pass_on_alert_endpoints(actor, from_id) do
    hooks =
      Repo.all(
        from(h in Techat.RoomAlerts.Hook,
          join: a in Member,
          on: a.id == h.agent_id,
          where: a.owner_id == ^from_id
        )
      )

    case {hooks, hooks != [] && heir(actor, from_id)} do
      {[], _} ->
        []

      {_, nil} ->
        []

      {hooks, to_id} ->
        agent_ids = Enum.map(hooks, & &1.agent_id)
        now = DateTime.utc_now(:second)

        Repo.update_all(from(a in Member, where: a.id in ^agent_ids),
          set: [owner_id: to_id, updated_at: now]
        )

        Repo.update_all(from(h in Techat.RoomAlerts.Hook, where: h.agent_id in ^agent_ids),
          set: [created_by_id: to_id]
        )

        hooks
        |> Enum.reject(&in_room?(to_id, &1.room_id))
        |> Enum.flat_map(fn hook ->
          {left, _} =
            Repo.delete_all(
              from(m in Techat.Chat.Membership,
                where: m.room_id == ^hook.room_id and m.member_id == ^hook.agent_id
              )
            )

          if left > 0, do: [hook.room_id], else: []
        end)
        |> Enum.uniq()
    end
  end

  # Who takes over from `from_id`: the owner acting, or the longest-standing
  # other active owner.
  defp heir(%Scope{member: %Member{id: me}}, from_id) when me != from_id, do: me

  defp heir(_actor, from_id) do
    Repo.one(
      from(m in Member,
        where: m.role == "owner" and is_nil(m.deactivated_at) and m.id != ^from_id,
        where: m.kind == "person",
        order_by: [asc: m.id],
        limit: 1,
        select: m.id
      )
    )
  end

  defp in_room?(member_id, room_id) do
    Repo.exists?(
      from(m in Techat.Chat.Membership,
        where: m.room_id == ^room_id and m.member_id == ^member_id
      )
    )
  end

  defp announce_rooms(room_ids) do
    for id <- room_ids, %Techat.Chat.Room{} = room <- [Repo.get(Techat.Chat.Room, id)] do
      Techat.Chat.Events.to_room(id, {:room_updated, room})
    end

    :ok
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
