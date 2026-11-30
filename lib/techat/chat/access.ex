defmodule Techat.Chat.Access do
  @moduledoc """
  The access rule, in one place. `check_read/2` answers "may this member read
  this room" and `check_post/2` "may this member post here". Every read,
  post, edit, delete, subscribe and page of history in `Techat.Chat` goes
  through them.

  A member may read an open room, and a private room they belong to. They may
  post where they belong, unless the room is archived. A deactivated member
  may do neither. A private room someone does not belong to answers
  `{:error, :not_found}`, the same as a room that does not exist.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}
  alias Techat.Chat.{Membership, Room}

  @doc "`:ok` when the member may read the room, else `{:error, :not_found}`."
  def check_read(%Scope{member: %Member{id: member_id}}, %Room{} = room) do
    if Repo.exists?(readable_query(member_id, room.id)), do: :ok, else: {:error, :not_found}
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

  @doc "True when the member is active, as the database has it now."
  def active?(%Scope{member: %Member{id: id}}),
    do: Repo.exists?(from(m in Member, where: m.id == ^id and is_nil(m.deactivated_at)))

  def active?(_scope), do: false

  @doc """
  The rooms a member may read, as a query: none when the member is
  deactivated. List functions start from it, so a list never shows a room a
  single read would refuse.
  """
  def readable_rooms(%Scope{member: %Member{id: member_id}}) do
    from(r in Room,
      as: :room,
      where: exists(active_member(member_id)),
      where:
        r.kind == "open" or
          exists(
            from(m in Membership,
              where: m.room_id == parent_as(:room).id and m.member_id == ^member_id
            )
          )
    )
  end

  def readable_rooms(_scope), do: from(r in Room, where: false)

  defp readable_query(member_id, room_id) do
    from(r in readable_rooms(%Scope{member: %Member{id: member_id}}), where: r.id == ^room_id)
  end

  defp active_member(member_id),
    do: from(m in Member, where: m.id == ^member_id and is_nil(m.deactivated_at))

  defp member?(member_id, room_id),
    do:
      Repo.exists?(
        from(m in Membership, where: m.room_id == ^room_id and m.member_id == ^member_id)
      )
end
