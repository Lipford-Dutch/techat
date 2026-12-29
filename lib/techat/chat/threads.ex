defmodule Techat.Chat.Threads do
  @moduledoc """
  Threads: replies under a top-level message, who follows a thread and what
  they have read. A thread is one level deep; a reply to a reply joins the
  same parent. Whoever may read a room may read its threads, and nothing
  else; every function checks through `Techat.Chat.Access`. Reached through
  `Techat.Chat`.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}
  alias Techat.Chat.{Access, Events, Membership, Message, Room, ThreadFollow}

  @page_size 50
  @threads_page_size 30

  @doc "How many replies one page of a thread holds."
  def page_size, do: @page_size

  @doc "How many threads one page of `/threads` holds."
  def threads_page_size, do: @threads_page_size

  @doc """
  The thread for a message in `room`: its top-level parent, with author, room
  and latest replier. A reply's id opens its parent's thread. Answers
  `{:error, :not_found}` when the message is not in that room or the member
  may not read it.
  """
  def get_thread(scope, %Room{} = room, id) do
    with {:ok, id} <- Techat.Accounts.parse_id(id),
         :ok <- Access.check_read(scope, room),
         %Message{} = message <-
           Repo.one(from(m in Message, where: m.id == ^id and m.room_id == ^room.id)) ||
             {:error, :not_found} do
      parent = if message.parent_id, do: Repo.get!(Message, message.parent_id), else: message
      {:ok, Repo.preload(parent, [:room | Message.shown()])}
    end
  end

  @doc """
  A page of a thread's replies, oldest first, as `{:ok, replies, more?}`.
  Without `:before` it is the newest page; with `before: id` the page just
  older than that reply. `more?` says whether older replies remain.
  """
  def list_replies(scope, %Message{} = parent, opts \\ []) do
    with %Room{} = room <- Repo.get(Room, parent.room_id) || {:error, :not_found},
         :ok <- Access.check_read(scope, room),
         {:ok, query} <- before(from(m in Message, where: m.parent_id == ^parent.id), opts) do
      replies =
        from(m in query,
          order_by: [desc: m.id],
          limit: ^(@page_size + 1),
          preload: ^Message.shown()
        )
        |> Repo.all()

      {:ok, replies |> Enum.take(@page_size) |> Enum.reverse(), length(replies) > @page_size}
    end
  end

  @around 12

  @doc """
  The replies around one reply, oldest first, as `{:ok, replies, older?,
  newer?}`: up to #{@around} before it, itself, and up to #{@around} after. A
  search result that is a reply opens its thread here. `{:error,
  :not_found}` when the id is not a reply of this thread.
  """
  def list_replies_around(scope, %Message{} = parent, id) do
    with %Room{} = room <- Repo.get(Room, parent.room_id) || {:error, :not_found},
         :ok <- Access.check_read(scope, room),
         {:ok, id} <- Techat.Accounts.parse_id(id),
         true <-
           Repo.exists?(from(m in Message, where: m.id == ^id and m.parent_id == ^parent.id)) do
      replies = from(m in Message, where: m.parent_id == ^parent.id, preload: ^Message.shown())

      older =
        Repo.all(
          from(m in replies, where: m.id <= ^id, order_by: [desc: m.id], limit: ^(@around + 1))
        )

      newer =
        Repo.all(
          from(m in replies, where: m.id > ^id, order_by: [asc: m.id], limit: ^(@around + 1))
        )

      {:ok, Enum.reverse(Enum.take(older, @around)) ++ Enum.take(newer, @around),
       length(older) > @around, length(newer) > @around}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc """
  The replies after `after_id`, oldest first, as `{:ok, replies, more?}`, at
  most #{@page_size}: what is left of a thread opened part way through.
  """
  def list_replies_after(scope, %Message{} = parent, after_id) do
    with %Room{} = room <- Repo.get(Room, parent.room_id) || {:error, :not_found},
         :ok <- Access.check_read(scope, room),
         {:ok, after_id} <- Techat.Accounts.parse_id(after_id) do
      replies =
        from(m in Message,
          where: m.parent_id == ^parent.id and m.id > ^after_id,
          order_by: [asc: m.id],
          limit: ^(@page_size + 1),
          preload: ^Message.shown()
        )
        |> Repo.all()

      {:ok, Enum.take(replies, @page_size), length(replies) > @page_size}
    end
  end

  @doc false
  # Saves a reply inside the transaction `Techat.Chat.create_message/3`
  # opened, after its checks: the reply, the parent's count and latest
  # reply, and the follows. The replier has read the thread up to their
  # reply; the parent's author follows from the first reply unless they
  # stopped. In a direct message so does everyone else in it, so a reply
  # there is never silent.
  def insert_reply(scope, %Message{} = parent, changeset, attrs) do
    me = scope.member.id

    changeset
    |> Ecto.Changeset.put_change(:parent_id, parent.id)
    |> Ecto.Changeset.put_change(:also_in_room, also_in_room?(attrs))
    |> Repo.insert()
    |> case do
      {:ok, reply} ->
        recount(parent.id)
        upsert_follow(me, parent.id, reply.id)
        insert_follow(parent.author_id, parent.id, 0)
        if parent.room.kind == "direct", do: follow_all(parent, reply)
        Techat.Questions.answer_if_asked(parent, reply)
        {:ok, reply}

      error ->
        error
    end
  end

  # Any value but true or "true" (a hand-sent map, a list) means no.
  defp also_in_room?(attrs),
    do: (Map.get(attrs, "also_in_room") || Map.get(attrs, :also_in_room)) in [true, "true"]

  @doc false
  # Sets the parent's reply count and latest reply from its replies that are
  # not removed. Runs inside the transaction that adds or removes a reply,
  # which holds SQLite's write lock, so two at once both count.
  def recount(parent_id) do
    Repo.query!(
      """
      UPDATE messages SET
        reply_count = (SELECT count(*) FROM messages r
                       WHERE r.parent_id = ?1 AND r.deleted_at IS NULL),
        last_reply_at = (SELECT r.inserted_at FROM messages r
                         WHERE r.parent_id = ?1 AND r.deleted_at IS NULL
                         ORDER BY r.id DESC LIMIT 1),
        last_replier_id = (SELECT r.author_id FROM messages r
                           WHERE r.parent_id = ?1 AND r.deleted_at IS NULL
                           ORDER BY r.id DESC LIMIT 1)
      WHERE id = ?1
      """,
      [parent_id]
    )

    :ok
  end

  @doc false
  # Tells the room the parent's count changed, and its followers that their
  # unread threads may have.
  def parent_changed(parent_id) do
    parent = Repo.preload(Repo.get!(Message, parent_id), Message.shown())
    Events.to_room(parent.room_id, {:thread_changed, parent})
    Events.threads_changed(follower_ids(parent_id))
  end

  @doc """
  Makes the acting member follow the thread of a message they may read (a
  reply's id follows its parent). Following again is harmless. A reply also makes
  each member it mentions follow the thread.
  """
  def follow_thread(scope, message_id) do
    with {:ok, parent} <- find_parent(scope, message_id) do
      upsert_follow(scope.member.id, parent.id, nil)
      Events.threads_changed(scope.member.id)
      :ok
    end
  end

  @doc "Stops the acting member following a thread; it leaves `/threads`."
  def unfollow_thread(scope, message_id) do
    with {:ok, parent} <- find_parent(scope, message_id) do
      Repo.update_all(follow_query(scope.member.id, parent.id), set: [following: false])
      Events.threads_changed(scope.member.id)
      :ok
    end
  end

  @doc "True when the acting member follows the thread."
  def following?(%Scope{member: %Member{id: me}}, %Message{id: parent_id}) do
    Repo.exists?(from(f in follow_query(me, parent_id), where: f.following))
  end

  @doc "Marks every reply in the thread read for the acting member, if they follow it."
  def mark_thread_read(%Scope{member: %Member{id: me}} = scope, %Message{} = parent) do
    with %Room{} = room <- Repo.get(Room, parent.room_id),
         :ok <- Access.check_read(scope, room),
         last when is_integer(last) <-
           Repo.one(from(m in Message, where: m.parent_id == ^parent.id, select: max(m.id))) do
      {count, _} =
        Repo.update_all(
          from(f in follow_query(me, parent.id), where: f.last_read_reply_id < ^last),
          set: [last_read_reply_id: last]
        )

      if count > 0, do: Events.threads_changed(me)
    end

    :ok
  end

  def mark_thread_read(_scope, _parent), do: :ok

  @doc """
  One page of the threads the member follows in rooms they are a member of
  now: those with unread replies first, then the rest, newest activity
  first, as `{threads, more?}`. Each is `%{parent: message, unread?:
  boolean}`, the parent with its author, room and latest replier. A thread
  in an archived room is listed but never unread. Leaving a room hides its
  threads; the follows stay, so rejoining brings them back. Pages start at 1.
  """
  def list_followed_threads(%Scope{member: %Member{id: me}} = scope, page \\ 1)
      when is_integer(page) and page > 0 do
    rows =
      from([f, p, r] in followed(scope),
        order_by: [
          desc: is_nil(r.archived_at) and exists(unread_replies(me)),
          desc: coalesce(p.last_reply_at, p.inserted_at),
          desc: p.id
        ],
        offset: ^((page - 1) * @threads_page_size),
        limit: ^(@threads_page_size + 1),
        select: %{parent: p, unread?: is_nil(r.archived_at) and exists(unread_replies(me))}
      )
      |> Repo.all()

    parents =
      rows
      |> Enum.map(& &1.parent)
      |> Repo.preload([:uploads, room: :members, author: :owner, last_replier: :owner])

    # SQLite answers EXISTS with 1 or 0.
    threads =
      Enum.zip_with(rows, parents, fn row, parent ->
        %{parent: parent, unread?: row.unread? in [true, 1]}
      end)
      |> Enum.take(@threads_page_size)

    {threads, length(rows) > @threads_page_size}
  end

  @doc "How many threads the member follows that hold replies they have not read."
  def unread_thread_count(%Scope{member: %Member{id: me}} = scope) do
    from([f, p, r] in followed(scope),
      where: is_nil(r.archived_at) and exists(unread_replies(me)),
      select: count(p.id)
    )
    |> Repo.one()
  end

  def unread_thread_count(_scope), do: 0

  # The member's followed threads in rooms they belong to now and may read
  # (an active member); bindings :follow, :parent and the room.
  defp followed(%Scope{member: %Member{id: me}} = scope) do
    readable = from(r in Access.readable_rooms(scope), select: r.id)

    from(f in ThreadFollow,
      as: :follow,
      join: p in Message,
      as: :parent,
      on: p.id == f.parent_id,
      join: r in Room,
      on: r.id == p.room_id,
      join: m in Membership,
      as: :membership,
      on: m.room_id == r.id and m.member_id == ^me,
      where: f.member_id == ^me and f.following and r.id in subquery(readable)
    )
  end

  # Replies by others after the follower's marker, not removed.
  defp unread_replies(me) do
    from(r in Message,
      left_join: mention in Techat.Chat.Mention,
      on: mention.message_id == r.id and mention.member_id == ^me,
      where:
        (parent_as(:membership).notification_level in ["everything", "all"] or
           (parent_as(:membership).notification_level == "mentions" and not is_nil(mention.id))) and
          r.parent_id == parent_as(:parent).id and
          r.id > parent_as(:follow).last_read_reply_id and
          r.author_id != ^me and is_nil(r.deleted_at)
    )
  end

  defp find_parent(scope, message_id) do
    with {:ok, id} <- Techat.Accounts.parse_id(message_id),
         %Message{} = message <- Repo.get(Message, id) || {:error, :not_found},
         %Room{} = room <- Repo.get(Room, message.room_id) || {:error, :not_found} do
      get_thread(scope, room, message.id)
    end
  end

  defp follow_query(member_id, parent_id),
    do: from(f in ThreadFollow, where: f.member_id == ^member_id and f.parent_id == ^parent_id)

  # Follows, or follows again; the marker moves forward to `last_read`
  # (a reply's id when the member has just posted it), never back.
  defp upsert_follow(member_id, parent_id, last_read) do
    now = DateTime.utc_now(:second)

    Repo.insert_all(ThreadFollow, [follow_row(member_id, parent_id, last_read || 0, now)],
      on_conflict: follow_again(last_read || 0, now),
      conflict_target: [:member_id, :parent_id]
    )
  end

  defp follow_again(last_read, now) do
    from(f in ThreadFollow,
      update: [
        set: [
          following: true,
          updated_at: ^now,
          last_read_reply_id: fragment("max(?, ?)", f.last_read_reply_id, ^last_read)
        ]
      ]
    )
  end

  defp insert_follow(member_id, parent_id, last_read) do
    now = DateTime.utc_now(:second)

    Repo.insert_all(ThreadFollow, [follow_row(member_id, parent_id, last_read, now)],
      on_conflict: :nothing,
      conflict_target: [:member_id, :parent_id]
    )
  end

  # Everyone in the parent's room follows its thread, unread from this reply
  # on; whoever follows it already, or stopped, stays as they are.
  defp follow_all(parent, reply) do
    ids =
      Repo.all(from(m in Membership, where: m.room_id == ^parent.room_id, select: m.member_id))

    Enum.each(ids, &insert_follow(&1, parent.id, reply.id - 1))
  end

  defp follow_row(member_id, parent_id, last_read, now) do
    %{
      member_id: member_id,
      parent_id: parent_id,
      last_read_reply_id: last_read,
      following: true,
      inserted_at: now,
      updated_at: now
    }
  end

  defp follower_ids(parent_id) do
    Repo.all(
      from(f in ThreadFollow,
        where: f.parent_id == ^parent_id and f.following,
        select: f.member_id
      )
    )
  end

  defp before(query, opts) do
    case opts[:before] do
      nil ->
        {:ok, query}

      id ->
        case Techat.Accounts.parse_id(id) do
          {:ok, id} -> {:ok, where(query, [m], m.id < ^id)}
          _ -> {:error, :bad_cursor}
        end
    end
  end
end
