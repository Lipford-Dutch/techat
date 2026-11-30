defmodule Techat.Chat.Messages do
  @moduledoc """
  Posting, editing, removing and paging through messages. Each function
  checks access through `Techat.Chat.Access` first. A message is saved, with
  the members it mentions, then broadcast on its room's topic as the saved
  record, and as a small signal on its activity topic for unread counts.
  The room's list holds top-level messages and the replies also sent to the
  room; a message with a parent is posted by `Techat.Chat.Threads`. Reached
  through `Techat.Chat`.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Chat.{Access, Events, Mentions, Message, PostLimiter, Room, Threads}

  # What every message shown comes with: its author, the latest replier of
  # its thread, and who it mentions.
  @preload [:author, :last_replier, mentions: :member]

  @page_size 50
  @catch_up_limit 500

  @doc "How many messages one page of history holds."
  def page_size, do: @page_size

  @doc "The most messages a reconnecting client is sent to catch up."
  def catch_up_limit, do: @catch_up_limit

  @doc """
  A page of the room's history, oldest first, as `{:ok, messages, more?}`.
  Without `:before` it is the newest page; with `before: id` the page just
  older than that message. `more?` says whether older messages remain.
  """
  def list_messages(scope, %Room{} = room, opts \\ []) do
    limit = min(Keyword.get(opts, :limit, @page_size), @catch_up_limit)

    with :ok <- Access.check_read(scope, room),
         {:ok, query} <- before(room_query(room.id), opts[:before]) do
      messages =
        from(m in query, order_by: [desc: m.id], limit: ^(limit + 1), preload: ^@preload)
        |> Repo.all()

      {:ok, messages |> Enum.take(limit) |> Enum.reverse(), length(messages) > limit}
    end
  end

  @doc """
  The messages newer than `after_id`, oldest first, as `{:ok, messages,
  more?}`, at most #{@catch_up_limit}: what a client that reconnects has
  missed. `more?` is true when there were more than that.
  """
  def list_messages_after(scope, %Room{} = room, after_id) do
    with :ok <- Access.check_read(scope, room),
         {:ok, after_id} <- parse_cursor(after_id) do
      messages =
        from(m in room_query(room.id),
          where: m.id > ^after_id,
          order_by: [asc: m.id],
          limit: ^(@catch_up_limit + 1),
          preload: ^@preload
        )
        |> Repo.all()

      {:ok, Enum.take(messages, @catch_up_limit), length(messages) > @catch_up_limit}
    end
  end

  @doc """
  What a client that reconnects is sent, given the newest message it holds:
  the page up to that message and everything after it, oldest first, as
  `{:ok, messages, more?}`, so none is missing and none comes twice. When
  more than #{@catch_up_limit} were missed it is the newest page instead.
  """
  def catch_up(scope, %Room{} = room, last_id) do
    with {:ok, last_id} <- parse_cursor(last_id),
         {:ok, missed, false} <- list_messages_after(scope, room, last_id),
         {:ok, held, more?} <- list_messages(scope, room, before: last_id + 1) do
      {:ok, held ++ missed, more?}
    else
      {:ok, _missed, true} -> list_messages(scope, room)
      {:error, :bad_cursor} -> list_messages(scope, room)
      error -> error
    end
  end

  @doc "One message the member may read, with its author."
  def get_message(scope, id) do
    with {:ok, id} <- Techat.Accounts.parse_id(id),
         %Message{} = message <-
           Repo.get(Message, id) |> Repo.preload([:room | @preload]) || {:error, :not_found},
         :ok <- Access.check_read(scope, message.room) do
      {:ok, message}
    end
  end

  @doc "The message just before this one in its room, or nil."
  def previous_message(scope, %Message{} = message) do
    with %Room{} = room <- Repo.get(Room, message.room_id),
         :ok <- Access.check_read(scope, room) do
      from(m in room_query(room.id),
        where: m.id < ^message.id,
        order_by: [desc: m.id],
        limit: 1,
        preload: ^@preload
      )
      |> Repo.one()
    else
      _ -> nil
    end
  end

  @doc "A changeset for the composer."
  def change_message(attrs \\ %{}), do: Message.body_changeset(%Message{}, attrs)

  @doc """
  Posts a message as the acting member. Refused with `{:error, reason}` when
  they may not post (see `Techat.Chat.Access.check_post/2`), with
  `{:error, :too_fast}` past the rate in `Techat.Chat.PostLimiter`, or with
  a changeset when the body is blank, too long or too nested.

  With a `"parent_id"` it is a thread reply (see `Techat.Chat.Threads`), and
  `"also_in_room"` shows it in the room's list too. A parent not in this
  room answers `{:error, :not_found}`. A reply passes the same body rules
  and the same post limit as any message.
  """
  def create_message(scope, %Room{} = room, attrs) do
    # Rendering happens before the write lock; every check after it, so a
    # room archived or left a moment ago refuses the message. Mentions are
    # resolved against the room's members other than the author.
    changeset =
      Message.body_changeset(
        %Message{room_id: room.id},
        attrs,
        &Mentions.candidates(room.id, scope.member.id, &1)
      )

    result =
      Repo.transaction(fn ->
        with :ok <- Access.check_post(scope, room),
             {:ok, parent} <- reply_parent(scope, room, attrs),
             true <- changeset.valid? || {:error, Map.put(changeset, :action, :insert)},
             :ok <- PostLimiter.hit(scope.member.id),
             changeset = Ecto.Changeset.put_change(changeset, :author_id, scope.member.id),
             {:ok, message} <- insert(scope, parent, changeset, attrs) do
          Mentions.put_mentions(message, message.mention_ids)
          message
        else
          {:error, reason} -> Repo.rollback(reason)
        end
      end)

    with {:ok, message} <- result do
      message = Repo.preload(message, @preload)
      Events.message(:message_created, message)
      Events.activity(room.id, :created, message)

      if message.parent_id do
        Threads.parent_changed(message.parent_id)
        Mentions.follow_mentioned(message, message.mention_ids)
      end

      {:ok, message}
    end
  end

  defp reply_parent(scope, room, attrs) do
    case Map.get(attrs, "parent_id") || Map.get(attrs, :parent_id) do
      blank when blank in [nil, ""] -> {:ok, nil}
      parent_id -> Threads.get_thread(scope, room, parent_id)
    end
  end

  defp insert(_scope, nil, changeset, _attrs), do: Repo.insert(changeset)

  defp insert(scope, parent, changeset, attrs),
    do: Threads.insert_reply(scope, parent, changeset, attrs)

  @doc "Edits the acting member's own message. Anyone else's answers `{:error, :not_found}`."
  def update_message(scope, id, attrs) do
    with {:ok, message} <- own_message(scope, id) do
      changeset =
        message
        |> Message.body_changeset(
          attrs,
          &Mentions.candidates(message.room_id, scope.member.id, &1)
        )
        |> Ecto.Changeset.put_change(:edited_at, DateTime.utc_now(:second))

      # An edit counts against the same per-member rate as a post.
      with true <- changeset.valid? || {:error, Map.put(changeset, :action, :update)},
           :ok <- PostLimiter.hit(scope.member.id),
           {:ok, message} <- Repo.transact(fn -> update_with_mentions(changeset) end) do
        message = Repo.preload(message, [mentions: :member], force: true)
        Events.message(:message_updated, message)
        Events.activity(message.room_id, :changed, message)
        if message.parent_id, do: Mentions.follow_mentioned(message, message.mention_ids)
        {:ok, message}
      end
    end
  end

  # An unchanged body keeps the mentions it has.
  defp update_with_mentions(changeset) do
    with {:ok, message} <- Repo.update(changeset) do
      if Ecto.Changeset.changed?(changeset, :body),
        do: Mentions.put_mentions(message, message.mention_ids)

      {:ok, message}
    end
  end

  @doc """
  Removes the acting member's own message: it stays in place, marked removed,
  and its text is gone from the database. A removed reply no longer counts
  in its parent's reply count or latest reply.
  """
  def delete_message(scope, id) do
    with {:ok, message} <- own_message(scope, id) do
      # A reply's parent counts it out in the same transaction.
      {:ok, message} =
        Repo.transaction(fn ->
          Mentions.put_mentions(message, [])

          removed =
            message
            |> Ecto.Changeset.change(
              body: nil,
              body_html: nil,
              deleted_at: DateTime.utc_now(:second)
            )
            |> Repo.update!()

          if removed.parent_id, do: Threads.recount(removed.parent_id)
          removed
        end)

      message = %{message | mentions: []}
      Events.message(:message_deleted, message)
      Events.activity(message.room_id, :changed, message)
      if message.parent_id, do: Threads.parent_changed(message.parent_id)
      {:ok, message}
    end
  end

  # The member's own message, not yet removed, in a room they may still post in.
  defp own_message(scope, id) do
    with {:ok, message} <- get_message(scope, id),
         true <- message.author_id == scope.member.id || {:error, :not_found},
         true <- not Message.deleted?(message) || {:error, :not_found},
         :ok <- Access.check_post(scope, message.room) do
      {:ok, message}
    end
  end

  # The room's list: top-level messages and replies also sent to the room.
  defp room_query(room_id),
    do:
      from(m in Message,
        where: m.room_id == ^room_id and (is_nil(m.parent_id) or m.also_in_room)
      )

  defp before(query, nil), do: {:ok, query}

  defp before(query, id) do
    with {:ok, id} <- parse_cursor(id), do: {:ok, where(query, [m], m.id < ^id)}
  end

  defp parse_cursor(id) do
    case Techat.Accounts.parse_id(id) do
      {:ok, id} -> {:ok, id}
      _ -> {:error, :bad_cursor}
    end
  end
end
