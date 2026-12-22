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

  alias Techat.Chat.{
    Access,
    ActionLimiter,
    Direct,
    Events,
    Mentions,
    Message,
    PostLimiter,
    Room,
    Threads
  }

  alias Techat.Uploads
  alias Techat.Search.Index

  # What every message shown comes with (see `Message.shown/0`).
  @preload Message.shown()

  @page_size 50
  @catch_up_limit 500
  @around 25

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
  The page of history around one message, oldest first, as `{:ok, messages,
  older?, newer?}`: up to #{@around} messages before it, itself, and up to
  #{@around} after it. `older?` and `newer?` say whether more remain on each
  side. `{:error, :not_found}` when the message is not in this room. A search
  result opens the room here.
  """
  def list_messages_around(scope, %Room{} = room, id) do
    with :ok <- Access.check_read(scope, room),
         {:ok, id} <- parse_cursor(id),
         true <- Repo.exists?(from(m in room_query(room.id), where: m.id == ^id)) do
      older =
        from(m in room_query(room.id),
          where: m.id <= ^id,
          order_by: [desc: m.id],
          limit: ^(@around + 1),
          preload: ^@preload
        )
        |> Repo.all()

      newer =
        from(m in room_query(room.id),
          where: m.id > ^id,
          order_by: [asc: m.id],
          limit: ^(@around + 1),
          preload: ^@preload
        )
        |> Repo.all()

      {:ok, Enum.reverse(Enum.take(older, @around)) ++ Enum.take(newer, @around),
       length(older) > @around, length(newer) > @around}
    else
      false -> {:error, :not_found}
      {:error, :bad_cursor} -> {:error, :not_found}
      error -> error
    end
  end

  @doc """
  The messages newer than `after_id`, oldest first, as `{:ok, messages,
  more?}`, at most #{@catch_up_limit}: what a client that reconnects has
  missed. `more?` is true when there were more than that.
  """
  def list_messages_after(scope, %Room{} = room, after_id, opts \\ []) do
    limit = min(Keyword.get(opts, :limit, @catch_up_limit), @catch_up_limit)

    with :ok <- Access.check_read(scope, room),
         {:ok, after_id} <- parse_cursor(after_id) do
      messages =
        from(m in room_query(room.id),
          where: m.id > ^after_id,
          order_by: [asc: m.id],
          limit: ^(limit + 1),
          preload: ^@preload
        )
        |> Repo.all()

      {:ok, Enum.take(messages, limit), length(messages) > limit}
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
  Posts a message as the acting member, with any files (each
  `%{path: path, name: name}`, see `Techat.Uploads`). Refused with
  `{:error, reason}` when they may not post (see
  `Techat.Chat.Access.check_post/2`), when the files break a limit (see
  `Techat.Uploads.check_attachments/1` and
  `Techat.Uploads.count_against_limits/2`), with `{:error, :too_fast}` past
  the rate in `Techat.Chat.PostLimiter`, or with a changeset when the body
  is blank (with no files), too long or too nested.

  With a `"parent_id"` it is a thread reply (see `Techat.Chat.Threads`), and
  `"also_in_room"` shows it in the room's list too. A parent not in this
  room answers `{:error, :not_found}`. A reply passes the same body rules,
  file rules and post limit as any message.

  Order matters: everything that can refuse cheaply runs before any file's
  bytes are read, and a send refused by the upload limits does not count
  against the post limit; a send refused after the files were counted
  gives them back. The message, its mentions and its file rows are
  saved in one transaction that checks access again, so a room archived or
  left a moment ago refuses it; then it is broadcast. Mentions are resolved
  against the room's members other than the author.

  An agent's message may carry a `"work_label"`
  (`Techat.Chat.Message.work_label_changeset/2`); a person's never does,
  whatever the attrs say. `after_insert`, for other contexts
  (`Techat.Questions`), runs inside the transaction once the message is
  saved and must answer `{:ok, _}` or roll it back with `{:error, _}`.
  """
  def create_message(scope, %Room{} = room, attrs, files \\ [], after_insert \\ nil) do
    changeset =
      Message.body_changeset(
        %Message{room_id: room.id},
        attrs,
        &Mentions.candidates(room.id, scope.member.id, &1),
        files?: files != []
      )
      |> work_label(scope, attrs)

    with :ok <- Access.check_post(scope, room),
         {:ok, _parent} <- reply_parent(scope, room, attrs),
         true <- changeset.valid? || {:error, Map.put(changeset, :action, :insert)},
         {:ok, files} <- Uploads.check_attachments(files),
         :ok <- Uploads.count_against_limits(scope, files),
         {:ok, message} <-
           refund_unless_posted(scope, files, fn ->
             with :ok <- PostLimiter.hit(scope.member.id),
                  {:ok, files} <- Uploads.describe_all(files) do
               Uploads.with_stored(
                 files,
                 &insert_message(scope, room, changeset, attrs, &1, after_insert)
               )
             end
           end) do
      message = Repo.preload(message, @preload)
      Direct.unhide_direct(room)
      Events.message(:message_created, message)
      # Thumbnails are made after the message is out; it shows placeholders.
      Uploads.Thumbnails.queue(message.uploads)
      Events.activity(room.id, :created, message)
      Techat.Push.message_created(room, message)
      Techat.Webhooks.message_created(room, message)

      if message.parent_id do
        Threads.parent_changed(message.parent_id)
        Mentions.follow_mentioned(message, message.mention_ids)
        Techat.Questions.after_reply(message)
      end

      {:ok, message}
    end
  end

  defp work_label(changeset, %{member: %{kind: "agent"}}, attrs),
    do: Message.work_label_changeset(changeset, attrs)

  defp work_label(changeset, _scope, _attrs), do: changeset

  @doc false
  # Sends a message out again as `:message_updated`, as the database has it
  # now: a question card that closed shows its new state.
  def reannounce(message_id) do
    case Repo.get(Message, message_id) do
      %Message{} = message ->
        message = Repo.preload(message, @preload)
        Events.message(:message_updated, message)

      nil ->
        :ok
    end
  end

  # Files are counted against the upload limits before their bytes are
  # read. A send refused after that (posting too fast, an HEIC photo, a
  # file that could not be stored, a room archived a moment ago) gives back
  # what it counted, so a refusal never uses up the member's allowance.
  defp refund_unless_posted(scope, files, fun) do
    case fun.() do
      {:ok, _} = ok ->
        ok

      other ->
        Uploads.refund_limits(scope, files)
        other
    end
  rescue
    error ->
      Uploads.refund_limits(scope, files)
      reraise error, __STACKTRACE__
  end

  # The checks run again under the write lock (decision 47).
  defp insert_message(scope, room, changeset, attrs, stored, after_insert) do
    Repo.transact(fn ->
      with :ok <- Access.check_post(scope, room),
           {:ok, parent} <- reply_parent(scope, room, attrs),
           changeset = Ecto.Changeset.put_change(changeset, :author_id, scope.member.id),
           {:ok, message} <- insert(scope, parent, changeset, attrs),
           :ok <- Index.put(message),
           {:ok, _} <- if(after_insert, do: after_insert.(message), else: {:ok, nil}) do
        Mentions.put_mentions(message, message.mention_ids)
        Uploads.insert_attachments!(message, scope.member.id, stored)
        {:ok, message}
      end
    end)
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

  @doc "Agent-only edit for the API and MCP. Repeating an edit leaves its timestamp alone."
  def edit_agent_message(%{member: %{kind: "agent"}} = scope, id, body) do
    update_message(scope, id, %{"body" => body})
  end

  def edit_agent_message(_, _, _), do: {:error, :not_found}

  @doc "Edits the acting member's own message. Anyone else's answers `{:error, :not_found}`."
  def update_message(scope, id, attrs) do
    with {:ok, message} <- own_message(scope, id) do
      if scope.member.kind == "agent" and attrs["body"] == message.body do
        {:ok, message}
      else
        save_edit(scope, message, attrs)
      end
    end
  end

  defp save_edit(scope, message, attrs) do
    previous_body = message.body

    changeset =
      message
      |> Message.body_changeset(
        attrs,
        &Mentions.candidates(message.room_id, scope.member.id, &1),
        files?: message.uploads != []
      )
      |> Ecto.Changeset.put_change(:edited_at, DateTime.utc_now(:second))

    # An edit counts against the same per-member rate as a post.
    with true <- changeset.valid? || {:error, Map.put(changeset, :action, :update)},
         :ok <- PostLimiter.hit(scope.member.id),
         {:ok, message} <-
           Repo.transact(fn ->
             with {:ok, _} <- own_message(scope, message.id), do: update_with_mentions(changeset)
           end) do
      message = Repo.preload(message, [mentions: :member], force: true)
      Events.message(:message_updated, message)
      Events.activity(message.room_id, :changed, message)
      if message.body != previous_body, do: Techat.Webhooks.message_updated(message.room, message)
      if message.parent_id, do: Mentions.follow_mentioned(message, message.mention_ids)
      {:ok, message}
    end
  end

  # An unchanged body keeps the mentions it has. The search index is updated
  # in the same transaction.
  defp update_with_mentions(changeset) do
    with {:ok, message} <- Repo.update(changeset),
         :ok <- Index.put(message) do
      if Ecto.Changeset.changed?(changeset, :body),
        do: Mentions.put_mentions(message, message.mention_ids)

      {:ok, message}
    end
  end

  @doc """
  Removes the acting member's own message: it stays in place, marked removed,
  its text and reactions are gone from the database and its files from the disk (after the
  commit; a file already missing is no error). A removed reply no longer counts
  in its parent's reply count or latest reply.
  """
  def delete_message(scope, id) do
    with {:ok, message} <- own_message(scope, id),
         :ok <- ActionLimiter.hit(:delete, scope.member.id) do
      # A reply's parent counts it out in the same transaction; a waiting
      # question on the message is withdrawn in the same transaction.
      {:ok, {message, stored_names, withdrawn}} =
        Repo.transaction(fn ->
          Mentions.put_mentions(message, [])
          Techat.Chat.Reactions.delete_for_message(message.id)
          withdrawn = Techat.Questions.withdraw_for([message_id: message.id], "message_deleted")

          removed =
            message
            |> Ecto.Changeset.change(
              body: nil,
              body_html: nil,
              deleted_at: DateTime.utc_now(:second)
            )
            |> Ecto.Changeset.force_change(:pinned_at, nil)
            |> Ecto.Changeset.force_change(:pinned_by_id, nil)
            |> Repo.update!()

          :ok = Index.delete(removed.id)
          if removed.parent_id, do: Threads.recount(removed.parent_id)
          {removed, Uploads.delete_attachment_rows!(removed.id), withdrawn}
        end)

      Uploads.remove_files(stored_names)
      message = %{message | mentions: [], uploads: [], reactions: []}
      Events.message(:message_deleted, message)
      Events.activity(message.room_id, :changed, message)
      Techat.Webhooks.message_deleted(message.room, message)
      if message.parent_id, do: Threads.parent_changed(message.parent_id)
      if withdrawn != [], do: Techat.Questions.announce(withdrawn)
      Techat.Work.recheck(:message_id, message.id)
      {:ok, message}
    end
  end

  @doc """
  Removes the acting member's own message, or succeeds when it is already
  removed (while they may still post in its room). Used by the API and MCP
  so retries are idempotent.
  """
  def delete_message_idempotent(scope, id) do
    case delete_message(scope, id) do
      {:ok, message} ->
        {:ok, :deleted, message}

      {:error, :not_found} ->
        with {:ok, message} <- get_message(scope, id),
             true <- message.author_id == scope.member.id || {:error, :not_found},
             true <- Message.deleted?(message) || {:error, :not_found},
             :ok <- Access.check_post(scope, message.room) do
          {:ok, :already_deleted, message}
        end

      error ->
        error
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
