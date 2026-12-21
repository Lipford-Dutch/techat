defmodule Techat.Chat.Unread do
  @moduledoc """
  What a member has not read. Each membership holds the id of the last
  message read in its room; anything newer by someone else, not removed and
  in the room's list, is unread, and so is a thread-only reply that
  mentions the member. In a direct message every thread-only reply counts
  too, until its thread is read: there the thread's own marker
  (`Techat.Chat.ThreadFollow`) says what is unread. Counts for all of a
  member's rooms come from two queries. Live
  changes arrive as small signals (`Techat.Chat.Events`), and each page
  adjusts its own counts from them rather than asking the database again.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}
  alias Techat.Chat.{Access, Events, Membership, Mention, Message, Room, ThreadFollow}

  @doc """
  Unread counts for every room the member belongs to that has any, as
  `%{room_id => %{messages: n, mentions: n}}`. Archived rooms are left out.
  A direct message with unread thread-only replies also has `threads`, the
  part of those counts that only reading the thread clears, in the same
  shape. `reading: {room_id, message_id}` counts that room as read up to
  that message: a page showing it writes its marker a little later.
  """
  def counts(scope, opts \\ [])

  def counts(%Scope{} = scope, opts) do
    Map.merge(room_counts(scope, opts[:reading]), direct_thread_counts(scope), fn
      _room_id, listed, %{threads: threads} = in_threads ->
        %{
          messages: listed.messages + in_threads.messages,
          mentions: listed.mentions + in_threads.mentions,
          threads: threads
        }
    end)
  end

  def counts(_scope, _opts), do: %{}

  defp room_counts(%Scope{member: %Member{id: me}} = scope, reading) do
    {reading_id, upto} = reading || {0, 0}

    from(ms in Membership,
      join: r in subquery(Access.readable_rooms(scope)),
      on: r.id == ms.room_id and is_nil(r.archived_at),
      join: m in Message,
      on:
        m.room_id == ms.room_id and m.id > coalesce(ms.last_read_message_id, 0) and
          (ms.room_id != ^reading_id or m.id > ^upto) and
          m.author_id != ^me and is_nil(m.deleted_at),
      left_join: mn in Mention,
      on: mn.message_id == m.id and mn.member_id == ^me,
      where: ms.member_id == ^me and is_nil(ms.hidden_at),
      where:
        ms.notification_level in ["everything", "all"] or
          (ms.notification_level == "mentions" and not is_nil(mn.id)),
      # A reply only in its thread counts here only when it mentions you
      # (one in a direct message: `direct_thread_counts/1`).
      where:
        is_nil(m.parent_id) or m.also_in_room or
          (not is_nil(mn.id) and r.kind != "direct"),
      group_by: ms.room_id,
      select: {ms.room_id, count(m.id), count(mn.id)}
    )
    |> Repo.all()
    |> Map.new(fn {room_id, messages, mentions} ->
      {room_id, %{messages: messages, mentions: mentions}}
    end)
  end

  # Replies only in their thread, in direct messages, past the member's
  # marker in a thread they have not stopped following (everyone in a direct
  # message follows its threads, `Techat.Chat.Threads.insert_reply/4`).
  defp direct_thread_counts(%Scope{member: %Member{id: me}} = scope) do
    from(ms in Membership,
      join: r in subquery(Access.readable_rooms(scope)),
      on: r.id == ms.room_id and r.kind == "direct" and is_nil(r.archived_at),
      join: p in Message,
      on: p.room_id == r.id,
      join: f in ThreadFollow,
      on: f.parent_id == p.id and f.member_id == ^me and f.following,
      join: m in Message,
      on:
        m.parent_id == p.id and m.id > f.last_read_reply_id and not m.also_in_room and
          m.author_id != ^me and is_nil(m.deleted_at),
      left_join: mn in Mention,
      on: mn.message_id == m.id and mn.member_id == ^me,
      where: ms.member_id == ^me and is_nil(ms.hidden_at),
      where:
        ms.notification_level in ["everything", "all"] or
          (ms.notification_level == "mentions" and not is_nil(mn.id)),
      group_by: r.id,
      select: {r.id, count(m.id), count(mn.id)}
    )
    |> Repo.all()
    |> Map.new(fn {room_id, messages, mentions} ->
      counts = %{messages: messages, mentions: mentions}
      {room_id, Map.put(counts, :threads, counts)}
    end)
  end

  @doc """
  The message the "New" line goes above: the first in the room's list, by
  someone else and not removed, after `last_read`; nil when there is none.
  """
  def first_unread_id(%Scope{member: %Member{id: me}} = scope, %Room{id: room_id}, last_read) do
    readable = from(r in Access.readable_rooms(scope), select: r.id)

    Repo.one(
      from(m in Message,
        where: m.room_id == ^room_id and m.room_id in subquery(readable),
        where: m.id > ^last_read and m.author_id != ^me and is_nil(m.deleted_at),
        where: is_nil(m.parent_id) or m.also_in_room,
        select: min(m.id)
      )
    )
  end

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
  Where the "New" line was, as a page sends it back after reconnecting,
  checked: `{:ok, 0}` for "no line", `{:ok, id}` for a message in this
  room, which the member may read; else `{:error, :not_found}`.
  """
  def new_line(scope, %Room{id: room_id} = room, sent) do
    with :ok <- Access.check_read(scope, room) do
      case sent do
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
