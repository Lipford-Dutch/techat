defmodule Techat.Chat.Memberships do
  @moduledoc """
  Who is in which room: joining and leaving, adding someone to a private
  room, the rooms everyone joins on arrival, and the room a member last had
  open. A new membership starts with the room's history read, so joining
  never brings a pile of unread messages. Reached through `Techat.Chat`.
  A direct message's members are fixed: nobody joins, leaves or is added.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}
  alias Techat.Chat.{Access, Events, Membership, Room, Rooms, Unread}

  @addable_limit 200

  @doc "True when the member belongs to the room."
  def member?(%Scope{member: %Member{id: member_id}}, %Room{id: room_id}) do
    Repo.exists?(
      from(m in Membership, where: m.room_id == ^room_id and m.member_id == ^member_id)
    )
  end

  def member?(_scope, _room), do: false

  @doc """
  Joins an open room that is not archived. Joining twice is harmless. A
  private room cannot be joined this way; someone in it adds you. An agent
  never joins by itself: its owner adds it (`Techat.Accounts.Agents`), and
  a guest never joins by itself: someone in the room adds them.
  """
  def join_room(scope, room_id) do
    with true <- Access.full_member?(scope) || {:error, :not_found},
         {:ok, room} <- Rooms.get_room_by_id(scope, room_id),
         true <- room.kind == "open" || {:error, :not_found},
         true <- not Room.archived?(room) || {:error, :archived} do
      insert_membership(room.id, scope.member.id)
      Events.rooms_changed(scope.member.id)
      {:ok, room}
    end
  end

  @doc """
  Leaves a room. Anyone in a room may leave it, except the last active
  member of a private room (`{:error, :last_member}`): nobody could reach the
  room after them, so they archive it instead. The count and the delete run
  in one write transaction, so of two last members leaving at once one is
  refused. Nobody leaves a direct message (`{:error, :direct}`). A person
  who leaves takes the agents they own out of the room with them, so an
  agent is never in a room its owner cannot see. An agent leaves only when
  its owner removes it. Questions waiting in the room on the person who
  leaves, or asked by their agents, are withdrawn.
  """
  def leave_room(scope, room_id) do
    with true <- Access.person?(scope) || {:error, :not_found},
         {:ok, room} <- Rooms.get_room_by_id(scope, room_id),
         true <- not Room.direct?(room) || {:error, :direct},
         {:ok, withdrawn} <- Repo.transact(fn -> delete_membership(scope, room) end) do
      Techat.Questions.announce(withdrawn)
      Events.rooms_changed(scope.member.id)
      # Any page the member has open on the room checks its access again.
      Events.to_room(room.id, {:member_left, scope.member.id})
      Techat.Work.recheck(:room_id, room.id)
      {:ok, room}
    end
  end

  defp delete_membership(scope, room) do
    others =
      from(m in Membership,
        join: p in Member,
        on: p.id == m.member_id,
        where: m.room_id == ^room.id and m.member_id != ^scope.member.id,
        where: is_nil(p.deactivated_at) and p.kind == "person"
      )

    if room.kind == "private" and not Repo.exists?(others) do
      {:error, :last_member}
    else
      agents =
        Repo.all(from(a in Member, where: a.owner_id == ^scope.member.id, select: a.id))

      Repo.delete_all(
        from(m in Membership,
          where: m.room_id == ^room.id and m.member_id in ^[scope.member.id | agents]
        )
      )

      me = scope.member.id

      {:ok,
       Techat.Questions.withdraw_for([asked_id: me, room_id: room.id], "asked_left") ++
         Techat.Questions.withdraw_for([agent_ids: agents, room_id: room.id], "agent_removed")}
    end
  end

  @doc """
  Adds an active person to a private room, or a guest to an open one (a
  member joins an open room by themselves; a guest cannot). Only a person
  already in the room who is not a guest may, and not while it is archived.
  Agents are added by their owner (`Techat.Accounts.Agents.add_to_room/3`).
  """
  def add_member(scope, room_id, member_id) do
    with true <- Access.full_member?(scope) || {:error, :not_found},
         {:ok, room} <- Rooms.get_room_by_id(scope, room_id),
         true <- room.kind in ["private", "open"] || {:error, :not_found},
         :ok <- Access.check_post(scope, room),
         {:ok, member_id} <- Techat.Accounts.parse_id(member_id),
         %Member{} = member <- active_person(member_id) || {:error, :no_member},
         true <- (room.kind == "private" or member.role == "guest") || {:error, :no_member} do
      insert_membership(room.id, member.id)
      Events.rooms_changed(member.id)
      Events.to_room(room.id, {:room_updated, room})
      {:ok, member}
    end
  end

  @doc """
  Active people who are not yet in the room, by name, at most
  #{@addable_limit}: the choices for "Add a member". For an open room, only
  guests (everyone else joins by themselves). Empty for anyone who may not
  add to it.
  """
  def list_addable_members(scope, %Room{kind: kind} = room) when kind in ["private", "open"] do
    guests_only? = kind == "open"

    # Most installs have no guest: an open room then asks one query.
    if (not guests_only? or any_guest?()) and Access.full_member?(scope) and
         Access.can_post?(scope, room) do
      from(m in Member,
        where: m.kind == "person" and is_nil(m.deactivated_at),
        where: not (^guests_only?) or m.role == "guest",
        where:
          m.id not in subquery(
            from(ms in Membership, where: ms.room_id == ^room.id, select: ms.member_id)
          ),
        order_by: [asc: fragment("lower(?)", m.name), asc: m.id],
        limit: @addable_limit
      )
      |> Repo.all()
    else
      []
    end
  end

  def list_addable_members(_scope, _room), do: []

  defp any_guest?,
    do: Repo.exists?(from(m in Member, where: m.role == "guest" and is_nil(m.deactivated_at)))

  @doc false
  # Adds a new member to every room joined by default (`general` at the
  # start). Runs inside the transaction that creates the member.
  def join_default_rooms(%Member{} = member) do
    room_ids =
      Repo.all(from(r in Room, where: r.join_by_default and is_nil(r.archived_at), select: r.id))

    join_rooms(member, room_ids)
  end

  @doc false
  # Adds a new member to these rooms, each read up to its newest message: a
  # guest's invite rooms. Runs inside the transaction that creates the member.
  def join_rooms(%Member{id: member_id}, room_ids) do
    now = DateTime.utc_now(:second)

    rows =
      room_ids
      |> Enum.map(
        &%{
          room_id: &1,
          member_id: member_id,
          last_read_message_id: Repo.one(Unread.newest_id_query(&1)),
          inserted_at: now,
          updated_at: now
        }
      )

    Repo.insert_all(Membership, rows, on_conflict: :nothing)
    :ok
  end

  @doc "Notes that the member has the room open, for where they land after signing in."
  def mark_viewed(%Scope{member: %Member{id: member_id}}, %Room{id: room_id} = room) do
    now = DateTime.utc_now()

    if Room.direct?(room) do
      {unhidden, _} =
        Repo.update_all(
          from(m in Membership,
            where: m.room_id == ^room_id and m.member_id == ^member_id and not is_nil(m.hidden_at)
          ),
          set: [hidden_at: nil, last_viewed_at: now]
        )

      if unhidden > 0 do
        Events.rooms_changed(member_id)
      else
        Repo.update_all(
          from(m in Membership, where: m.room_id == ^room_id and m.member_id == ^member_id),
          set: [last_viewed_at: now]
        )
      end
    else
      Repo.update_all(
        from(m in Membership, where: m.room_id == ^room_id and m.member_id == ^member_id),
        set: [last_viewed_at: now]
      )
    end

    :ok
  end

  @doc """
  The room's active members, by name, at most #{@addable_limit}, for its
  member list and `@` completion; empty for anyone who may not read it.
  """
  def list_room_members(scope, %Room{} = room) do
    if Access.can_read?(scope, room) do
      from(m in Member,
        as: :member,
        join: ms in Membership,
        on: ms.member_id == m.id and ms.room_id == ^room.id,
        where: is_nil(m.deactivated_at),
        where:
          is_nil(m.owner_id) or
            exists(
              from(o in Member,
                where: o.id == parent_as(:member).owner_id and is_nil(o.deactivated_at)
              )
            ),
        order_by: [asc: fragment("lower(?)", m.name), asc: m.id],
        limit: @addable_limit,
        preload: :owner
      )
      |> Repo.all()
    else
      []
    end
  end

  @search_limit 8

  @doc """
  Active members of the room other than the acting one whose name starts
  with `prefix` (case-insensitive for ASCII letters), by name, at most
  #{@search_limit}: `@` completion in a room too big to send whole. Empty
  for anyone who may not read the room, or a prefix that is not text of at
  most 80 bytes.
  """
  def search_room_members(scope, %Room{} = room, prefix)
      when is_binary(prefix) and byte_size(prefix) <= 80 do
    if String.valid?(prefix) and Access.can_read?(scope, room) do
      pattern = String.replace(prefix, ~r/[\\%_]/, "\\\\\\0") <> "%"

      from(m in Member,
        join: ms in Membership,
        on: ms.member_id == m.id and ms.room_id == ^room.id,
        where: is_nil(m.deactivated_at) and m.id != ^scope.member.id,
        where: fragment("? LIKE ? ESCAPE '\\'", m.name, ^pattern),
        order_by: [asc: fragment("lower(?)", m.name), asc: m.id],
        limit: @search_limit,
        preload: :owner
      )
      |> Repo.all()
    else
      []
    end
  end

  def search_room_members(_scope, _room, _prefix), do: []

  @doc """
  The room a member lands in after signing in: the one they last had open,
  else `general`, else their first room, else nil.
  """
  def landing_room(%Scope{} = scope) do
    last_viewed_room(scope) || general_room(scope) || List.first(Rooms.list_my_rooms(scope))
  end

  defp last_viewed_room(scope) do
    from(r in Access.readable_rooms(scope),
      join: m in Membership,
      on: m.room_id == r.id and m.member_id == ^scope.member.id,
      where: is_nil(r.archived_at) and not is_nil(m.last_viewed_at),
      order_by: [desc: m.last_viewed_at],
      limit: 1
    )
    |> Repo.one()
  end

  defp general_room(scope) do
    case Rooms.get_room(scope, "general") do
      {:ok, %Room{archived_at: nil} = room} -> room
      _ -> nil
    end
  end

  @doc false
  # Puts a member in a room, read up to its newest message: `:ok`, or
  # `{:error, :not_found}` for an agent whose owner is not in the room.
  # That is the one rule every agent membership passes through (an agent is
  # in a room only while its owner is), checked in the same write
  # transaction as the insert. Joining twice is harmless. Callers check who
  # may act.
  def insert_membership(room_id, member_id) do
    Repo.transact(fn ->
      if agent_without_owner?(room_id, member_id) do
        {:error, :not_found}
      else
        last_read = Repo.one(Unread.newest_id_query(room_id))

        Repo.insert!(
          %Membership{room_id: room_id, member_id: member_id, last_read_message_id: last_read},
          on_conflict: :nothing,
          conflict_target: [:room_id, :member_id]
        )

        {:ok, :member}
      end
    end)
    |> case do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp agent_without_owner?(room_id, member_id) do
    Repo.exists?(
      from(a in Member,
        where: a.id == ^member_id and a.kind == "agent",
        where:
          is_nil(a.owner_id) or
            a.owner_id not in subquery(
              from(m in Membership, where: m.room_id == ^room_id, select: m.member_id)
            )
      )
    )
  end

  defp active_person(id) do
    Repo.one(
      from(m in Member, where: m.id == ^id and m.kind == "person" and is_nil(m.deactivated_at))
    )
  end

  def notification_levels(%Scope{member: %Member{id: id}}) do
    Repo.all(
      from m in Membership,
        where: m.member_id == ^id and m.notification_level != "all",
        select: {m.room_id, m.notification_level}
    )
    |> Map.new()
  end

  @doc """
  Puts the acting member's own membership of a room on a level
  (`Techat.Chat.Membership`). Every message is refused in a direct message,
  which notifies each message already.
  """
  def set_notification_level(scope, room, level) do
    with :ok <- Access.check_read(scope, room),
         :ok <- level_allowed(room, level),
         %Membership{} = membership <-
           Repo.get_by(Membership, member_id: scope.member.id, room_id: room.id) ||
             {:error, :not_joined},
         {:ok, updated} <-
           Repo.update(Membership.notification_changeset(membership, level),
             stale_error_field: :room_id
           ) do
      Events.rooms_changed([scope.member.id])
      {:ok, updated}
    end
  end

  defp level_allowed(%Room{kind: "direct"}, "everything"), do: {:error, :not_allowed}
  defp level_allowed(_room, _level), do: :ok
end
