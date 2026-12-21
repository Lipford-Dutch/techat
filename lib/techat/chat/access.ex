defmodule Techat.Chat.Access do
  @moduledoc """
  The access rule, in one place. `check_read/2` answers "may this member read
  this room" and `check_post/2` "may this member post here". Every read,
  post, edit, delete, subscribe and page of history in `Techat.Chat` goes
  through them.

  A person may read an open room, and a private room or direct message they
  belong to. An agent may read only the rooms it was added to, open ones
  included, and never a direct message: for an agent the answer is
  membership alone. A guest (a person whose role is `guest`) is the same:
  only the rooms they were added to, and the direct messages they are in;
  for them an open room is not readable until someone adds them. Anyone may post where they belong, unless the room is
  archived. A deactivated member may do neither, and neither may an agent
  whose owner is deactivated. A room someone may not read answers
  `{:error, :not_found}`, the same as a room that does not exist.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}
  alias Techat.Chat.{Membership, Room}

  @doc "`:ok` when the member may read the room, else `{:error, :not_found}`."
  def check_read(%Scope{member: %Member{}} = scope, %Room{} = room) do
    if Repo.exists?(from(r in readable_rooms(scope), where: r.id == ^room.id)),
      do: :ok,
      else: {:error, :not_found}
  end

  def check_read(_scope, _room), do: {:error, :not_found}

  @doc """
  `:ok` when the member may post in the room. Otherwise `{:error, reason}`:
  `:not_found` when they may not read it, `:not_joined` for an open room they
  have not joined, `:archived` for a room archived in the database (whatever
  the struct passed in says).
  """
  def check_post(scope, %Room{} = room) do
    with :ok <- check_read(scope, room) do
      cond do
        not member?(scope.member.id, room.id) -> {:error, :not_joined}
        archived_now?(room.id) -> {:error, :archived}
        true -> :ok
      end
    end
  end

  def check_post(_scope, _room), do: {:error, :not_found}

  # Read from the database, not the struct the caller holds: a room archived
  # a moment ago is archived. Called inside the transaction that saves a
  # message, this holds until the message is in.
  defp archived_now?(room_id),
    do: Repo.exists?(from(r in Room, where: r.id == ^room_id and not is_nil(r.archived_at)))

  @doc "True when the member may read the room."
  def can_read?(scope, room), do: check_read(scope, room) == :ok

  @doc "True when the member may post in the room."
  def can_post?(scope, room), do: check_post(scope, room) == :ok

  @doc "True when the acting member is a person, not an agent."
  def person?(%Scope{member: %Member{kind: "person"}}), do: true
  def person?(_scope), do: false

  @doc """
  True when the acting member is a guest, as the database has it now (a
  LiveView's copy of the member may be older).
  """
  def guest?(%Scope{member: %Member{kind: "person", id: id}}),
    do: Repo.exists?(from(m in Member, where: m.id == ^id and m.role == "guest"))

  def guest?(_scope), do: false

  @doc """
  True when the acting member is an active person who is not a guest, as the
  database has it now: who may create, join and manage rooms, add people,
  own agents, make tokens and ask agents to start work. Every one of those
  context functions asks this, so a guest's hand-sent event or request gets
  the ordinary refusal.
  """
  def full_member?(%Scope{member: %Member{kind: "person", id: id}}) do
    Repo.exists?(from(m in active_member(id), where: m.role != "guest"))
  end

  def full_member?(_scope), do: false

  @doc "True when the member is active, as the database has it now."
  def active?(%Scope{member: %Member{id: id}}), do: Repo.exists?(active_member(id))

  def active?(_scope), do: false

  @doc """
  The rooms a member may read, as a query: none when the member is
  deactivated. List functions start from it, so a list never shows a room a
  single read would refuse.
  """
  def readable_rooms(%Scope{member: %Member{kind: "agent", id: member_id}}) do
    from(r in Room,
      as: :room,
      where: exists(active_member(member_id)),
      where: r.kind != "direct",
      where:
        exists(
          from(m in Membership,
            where: m.room_id == parent_as(:room).id and m.member_id == ^member_id
          )
        )
    )
  end

  def readable_rooms(%Scope{member: %Member{id: member_id}}) do
    from(r in Room,
      as: :room,
      where: exists(active_member(member_id)),
      where:
        (r.kind == "open" and
           exists(from(g in Member, where: g.id == ^member_id and g.role != "guest"))) or
          exists(
            from(m in Membership,
              where: m.room_id == parent_as(:room).id and m.member_id == ^member_id
            )
          )
    )
  end

  def readable_rooms(_scope), do: from(r in Room, where: false)

  @doc false
  # The member, while active; an agent also needs its owner active.
  def active_member(member_id) do
    from(m in Member,
      as: :acting,
      where: m.id == ^member_id and is_nil(m.deactivated_at),
      where:
        is_nil(m.owner_id) or
          exists(
            from(o in Member,
              where: o.id == parent_as(:acting).owner_id and is_nil(o.deactivated_at)
            )
          )
    )
  end

  defp member?(member_id, room_id),
    do:
      Repo.exists?(
        from(m in Membership, where: m.room_id == ^room_id and m.member_id == ^member_id)
      )
end
