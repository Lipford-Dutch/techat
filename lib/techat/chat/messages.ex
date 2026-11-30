defmodule Techat.Chat.Messages do
  @moduledoc """
  Posting, editing, removing and paging through messages. Each function
  checks access through `Techat.Chat.Access` first. A message is saved, then
  broadcast on its room's topic as the saved record. Reached through
  `Techat.Chat`.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Chat.{Access, Events, Message, PostLimiter, Room}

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
        from(m in query, order_by: [desc: m.id], limit: ^(limit + 1), preload: :author)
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
          preload: :author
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
           Repo.get(Message, id) |> Repo.preload([:author, :room]) || {:error, :not_found},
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
        preload: :author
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
  """
  def create_message(scope, %Room{} = room, attrs) do
    changeset = Message.body_changeset(%Message{room_id: room.id}, attrs)

    with :ok <- Access.check_post(scope, room),
         true <- changeset.valid? || {:error, Map.put(changeset, :action, :insert)},
         :ok <- PostLimiter.hit(scope.member.id),
         {:ok, message} <-
           changeset
           |> Ecto.Changeset.put_change(:author_id, scope.member.id)
           |> Repo.insert() do
      message = Repo.preload(message, :author)
      Events.to_room(room.id, {:message_created, message})
      {:ok, message}
    end
  end

  @doc "Edits the acting member's own message. Anyone else's answers `{:error, :not_found}`."
  def update_message(scope, id, attrs) do
    with {:ok, message} <- own_message(scope, id) do
      changeset =
        message
        |> Message.body_changeset(attrs)
        |> Ecto.Changeset.put_change(:edited_at, DateTime.utc_now(:second))

      with {:ok, message} <- Repo.update(changeset) do
        Events.to_room(message.room_id, {:message_updated, message})
        {:ok, message}
      end
    end
  end

  @doc """
  Removes the acting member's own message: it stays in place, marked removed,
  and its text is gone from the database.
  """
  def delete_message(scope, id) do
    with {:ok, message} <- own_message(scope, id) do
      {:ok, message} =
        message
        |> Ecto.Changeset.change(body: nil, body_html: nil, deleted_at: DateTime.utc_now(:second))
        |> Repo.update()

      Events.to_room(message.room_id, {:message_deleted, message})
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

  defp room_query(room_id), do: from(m in Message, where: m.room_id == ^room_id)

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
