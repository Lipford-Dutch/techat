defmodule Techat.Chat.Unread do
  @moduledoc """
  What a member has not read. Each membership holds the id of the last
  message read in its room; anything newer by someone else, not removed and
  in the room's list, is unread, and so is a thread-only reply that
  mentions the member (a thread's own unread replies are M4's). Counts for all of a member's rooms come from one query. Live
  changes arrive as small signals (`Techat.Chat.Events`), and each page
  adjusts its own counts from them rather than asking the database again.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}
  alias Techat.Chat.{Access, Events, Membership, Mention, Message, Room}

  @doc """
  Unread counts for every room the member belongs to that has any, as
  `%{room_id => %{messages: n, mentions: n}}`, in one query. Archived rooms
  are left out.
  """
  def counts(%Scope{member: %Member{id: me}} = scope) do
    from(ms in Membership,
      join: r in subquery(Access.readable_rooms(scope)),
      on: r.id == ms.room_id and is_nil(r.archived_at),
      join: m in Message,
      on:
        m.room_id == ms.room_id and m.id > coalesce(ms.last_read_message_id, 0) and
          m.author_id != ^me and is_nil(m.deleted_at),
      left_join: mn in Mention,
      on: mn.message_id == m.id and mn.member_id == ^me,
      where: ms.member_id == ^me,
      # A reply only in its thread counts here only when it mentions you.
      where: is_nil(m.parent_id) or m.also_in_room or not is_nil(mn.id),
      group_by: ms.room_id,
      select: {ms.room_id, count(m.id), count(mn.id)}
    )
    |> Repo.all()
    |> Map.new(fn {room_id, messages, mentions} ->
      {room_id, %{messages: messages, mentions: mentions}}
    end)
  end

  def counts(_scope), do: %{}

  @doc "The id of the last message the member has read in the room, or nil."
  def last_read_id(%Scope{member: %Member{id: me}}, %Room{id: room_id}) do
    Repo.one(
      from(ms in Membership,
        where: ms.room_id == ^room_id and ms.member_id == ^me,
        select: ms.last_read_message_id
      )
    )
  end

  def last_read_id(_scope, _room), do: nil

  @doc """
  Marks the room read up to a message, never backwards and never past the
  room's newest, and tells the member's other pages. One statement: it
  changes only the acting member's own membership, and only while they are
  active, so it needs no separate access check (someone with no membership
  has nothing to mark).
  """
  def mark_read(%Scope{member: %Member{id: me}}, %Room{id: room_id}, message_id)
      when is_integer(message_id) do
    newest = from(m in Message, where: m.room_id == ^room_id, select: max(m.id))
    active = from(m in Member, where: m.id == ^me and is_nil(m.deactivated_at))

    {count, _} =
      from(ms in Membership,
        where: ms.room_id == ^room_id and ms.member_id == ^me,
        where: is_nil(ms.last_read_message_id) or ms.last_read_message_id < ^message_id,
        where: ^message_id <= subquery(newest),
        where: exists(active)
      )
      |> Repo.update_all(set: [last_read_message_id: message_id])

    if count > 0, do: Events.read(me, room_id, message_id)
    :ok
  end

  def mark_read(_scope, _room, _message_id), do: {:error, :not_found}

  @doc """
  A read marker a page sends back after reconnecting, checked: `{:ok, 0}`
  for "nothing read", `{:ok, id}` for a message in this room, which the
  member may read; else `{:error, :not_found}`.
  """
  def read_marker(scope, %Room{id: room_id} = room, marker) do
    with :ok <- Access.check_read(scope, room) do
      case marker do
        m when m in [0, "0"] ->
          {:ok, 0}

        m ->
          with {:ok, id} <- Techat.Accounts.parse_id(m),
               true <-
                 Repo.exists?(from(x in Message, where: x.id == ^id and x.room_id == ^room_id)) ||
                   {:error, :not_found} do
            {:ok, id}
          end
      end
    end
  end

  @doc false
  # The newest message id in a room, for a membership that starts read.
  def newest_id_query(room_id),
    do: from(m in Message, where: m.room_id == ^room_id, select: max(m.id))

  @doc """
  Subscribes the calling process to the activity of these rooms, keeping
  only those the member may read.
  """
  def subscribe(%Scope{} = scope, room_ids) do
    allowed =
      from(r in Access.readable_rooms(scope), where: r.id in ^room_ids, select: r.id)
      |> Repo.all()

    Enum.each(allowed, &Events.subscribe(Events.activity_topic(&1)))
    allowed
  end

  @doc "Stops the calling process hearing these rooms' activity."
  def unsubscribe(room_ids),
    do: Enum.each(room_ids, &Events.unsubscribe(Events.activity_topic(&1)))
end
