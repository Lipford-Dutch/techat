defmodule TechatWeb.ThreadPanel do
  @moduledoc """
  The thread panel's state and events, attached to the room page with
  `attach/1` so `TechatWeb.RoomLive` stays about the room. It opens on
  `/rooms/:slug/threads/:message_id`, closes back to the room, posts and
  edits replies, follows and stops following, and keeps the open thread live
  from the room's topic. Every action calls `Techat.Chat`, which checks access.

  The panel's assigns: `thread` (nil when closed, else a map with the
  `parent`, `following?`, `more?`, `oldest_id`, the composer `form` and its
  `error`, the replies being edited with their forms, and who is typing in
  it) and the `thread_replies` stream.
  """
  import Phoenix.Component, only: [assign: 2, assign: 3, to_form: 2]
  use TechatWeb, :verified_routes

  import Phoenix.LiveView,
    only: [
      attach_hook: 4,
      connected?: 1,
      push_event: 3,
      push_patch: 2,
      put_flash: 3,
      stream: 4,
      stream_insert: 3
    ]

  alias Techat.Chat
  alias TechatWeb.{FormParams, MessageEntries, MessageEvents, MessageFiles, UploadComponents}

  # As in the room (`TechatWeb.RoomLive`): how long someone shows as typing,
  # and how often a page says so.
  @typing_ms Application.compile_env(:techat, :typing_ms, 5_000)
  @typing_every_ms Application.compile_env(:techat, :typing_every_ms, 2_000)

  @doc """
  Attaches the panel's hooks to the room page; call it from `mount/3`. The
  panel's composer takes files as `:reply_files`, with the room's rules.
  """
  def attach(socket) do
    socket
    |> assign(thread: nil)
    |> MessageFiles.allow(:reply_files)
    |> attach_hook(:thread_params, :handle_params, &handle_params/3)
    |> attach_hook(:thread_events, :handle_event, &handle_event/3)
    |> attach_hook(:thread_info, :handle_info, &handle_info/2)
  end

  ## Opening and closing

  defp handle_params(
         %{"message_id" => id} = params,
         _uri,
         %{assigns: %{live_action: :thread}} = socket
       ) do
    %{current_scope: scope, room: room} = socket.assigns

    case Chat.get_thread(scope, room, id) do
      {:ok, parent} ->
        {:cont, open(socket, parent, params["at"])}

      {:error, _} ->
        if connected?(socket) do
          {:cont,
           socket
           |> put_flash(:error, "That thread is not there. It may be in another room.")
           |> push_patch(to: ~p"/rooms/#{room.slug}")}
        else
          raise TechatWeb.NotFoundError
        end
    end
  end

  defp handle_params(_params, _uri, socket), do: {:cont, assign(socket, thread: nil)}

  # `at` is a reply a search result names: the thread then opens around it
  # and, while it stops short of the newest reply, does not append new ones.
  defp open(socket, parent, at) do
    scope = socket.assigns.current_scope
    {replies, more?, focus, latest?} = replies_for(scope, parent, at)
    read(socket, parent)

    socket =
      assign(socket,
        thread: %{
          parent: parent,
          following?: Chat.following?(scope, parent),
          more?: more?,
          oldest_id: replies |> List.first() |> then(&(&1 && &1.id)),
          newest_id: replies |> List.last() |> then(&(&1 && &1.id)),
          focus: focus,
          latest?: latest?,
          form: blank_form(),
          error: nil,
          # Replies with their edit form open, each with its form, kept
          # through any live redraw (`entry/3`).
          editing: %{},
          # Who is typing a reply here: member id => {name, until}.
          typing: %{},
          typing_sent_at: nil
        }
      )

    stream(socket, :thread_replies, Enum.map(replies, &entry(socket, &1)),
      reset: true,
      dom_id: &"thread-reply-#{&1.id}"
    )
  end

  # An open thread is read while its window has focus.
  defp read(socket, parent) do
    if connected?(socket) and socket.assigns.focused?,
      do: Chat.mark_thread_read(socket.assigns.current_scope, parent)
  end

  defp replies_for(scope, parent, at) do
    with at when is_binary(at) <- at,
         {:ok, replies, older?, newer?} <- Chat.list_replies_around(scope, parent, at) do
      {replies, older?, String.to_integer(at), not newer?}
    else
      _ ->
        {:ok, replies, more?} = Chat.list_replies(scope, parent)
        {replies, more?, nil, true}
    end
  end

  defp blank_form, do: to_form(%{"body" => "", "also_in_room" => "false"}, as: :reply)

  # Each reply shows its author and time; a thread is short enough not to
  # group. A reply being edited keeps its form whatever redraws it.
  defp entry(socket, reply, extra \\ %{}) do
    edit =
      with %{editing: editing} <- socket.assigns[:thread],
           {:ok, form} <- Map.fetch(editing, reply.id) do
        %{editing?: true, edit_form: form}
      else
        _ -> %{}
      end

    extra = %{day: nil} |> Map.merge(edit) |> Map.merge(extra)
    MessageEntries.entry(reply, nil, socket.assigns.zone, extra)
  end

  ## Events

  defp handle_event("close_thread", _params, %{assigns: %{thread: %{parent: parent}}} = socket) do
    {:halt,
     socket
     |> push_patch(to: ~p"/rooms/#{socket.assigns.room.slug}")
     |> push_event("thread:closed", %{id: parent.id})}
  end

  defp handle_event("thread_" <> action, params, %{assigns: %{thread: %{}}} = socket),
    do: {:halt, thread_event(action, params, socket)}

  # The window got the focus back (the room page hears it too): what arrived
  # in the open thread meanwhile is read now.
  defp handle_event(
         "window_focus",
         %{"focused" => true},
         %{assigns: %{thread: %{parent: parent}}} = socket
       ) do
    if connected?(socket), do: Chat.mark_thread_read(socket.assigns.current_scope, parent)
    {:cont, socket}
  end

  # With no thread open, or for an unknown name, a thread event changes nothing.
  defp handle_event("close_thread", _params, socket), do: {:halt, socket}
  defp handle_event("thread_" <> _, _params, socket), do: {:halt, socket}
  defp handle_event(_event, _params, socket), do: {:cont, socket}

  defp thread_event("send", params, socket) do
    %{current_scope: scope, room: room, thread: thread} = socket.assigns
    fields = FormParams.fields(params, "reply")

    attrs = %{
      "body" => Map.get(fields, "body", ""),
      "also_in_room" => Map.get(fields, "also_in_room", "false"),
      "parent_id" => thread.parent.id
    }

    # "Ask to start" sends with `intent=start`: the reply and its work
    # request are saved together, or neither is.
    post =
      if params["intent"] == "start",
        do: &Techat.Work.post_and_ask(scope, room, attrs, &1),
        else: &Chat.create_message(scope, room, attrs, &1)

    case MessageFiles.send(socket, :reply_files, post) do
      {:ok, _reply} when not thread.latest? ->
        # This page stops short of the newest reply, so the new one is not on
        # it: open the thread at its latest, the composer's draft gone.
        socket
        |> push_event("composer:sent", %{id: "thread-composer-body"})
        |> push_patch(to: ~p"/rooms/#{room.slug}/threads/#{thread.parent.id}")

      {:ok, _reply} ->
        # The reply itself arrives through the room's topic.
        socket
        |> put_thread(form: blank_form(), error: nil, following?: true)
        |> push_event("composer:sent", %{id: "thread-composer-body"})

      {:error, %Ecto.Changeset{} = changeset} ->
        put_thread(socket, form: to_form(attrs, as: :reply), error: first_error(changeset))

      {:error, reason} ->
        put_thread(socket, form: to_form(attrs, as: :reply), error: refusal(reason))
    end
  end

  defp thread_event("validate_upload", _params, socket), do: socket

  defp thread_event("cancel_upload", params, socket) do
    socket |> MessageFiles.cancel(:reply_files, params["ref"]) |> put_thread(error: nil)
  end

  defp thread_event("load_older", _params, %{assigns: %{thread: %{more?: true} = t}} = socket) do
    case Chat.list_replies(socket.assigns.current_scope, t.parent, before: t.oldest_id) do
      {:ok, [_ | _] = replies, more?} ->
        socket
        |> stream(:thread_replies, replies |> Enum.map(&entry(socket, &1)) |> Enum.reverse(),
          at: 0
        )
        |> put_thread(more?: more?, oldest_id: hd(replies).id)

      _ ->
        put_thread(socket, more?: false)
    end
  end

  defp thread_event("edit", %{"id" => id}, socket) do
    case own_reply(socket, id) do
      {:ok, reply} ->
        form = to_form(%{"body" => reply.body}, as: :message)

        socket =
          put_thread(socket, editing: Map.put(socket.assigns.thread.editing, reply.id, form))

        stream_insert(socket, :thread_replies, entry(socket, reply))

      _ ->
        socket
    end
  end

  defp thread_event("cancel_edit", %{"id" => id}, socket) do
    case own_reply(socket, id) do
      {:ok, reply} ->
        socket = not_editing(socket, reply.id)
        stream_insert(socket, :thread_replies, entry(socket, reply))

      _ ->
        socket
    end
  end

  defp thread_event("save_edit", %{"message_id" => id} = params, socket) do
    attrs = %{"body" => Map.get(FormParams.fields(params, "message"), "body", "")}

    with {:ok, reply} <- own_reply(socket, id) do
      case Chat.update_message(socket.assigns.current_scope, reply.id, attrs) do
        {:ok, _reply} ->
          not_editing(socket, reply.id)

        {:error, %Ecto.Changeset{} = changeset} ->
          form = to_form(Map.put(changeset, :action, :update), as: :message)

          socket =
            put_thread(socket, editing: Map.put(socket.assigns.thread.editing, reply.id, form))

          stream_insert(socket, :thread_replies, entry(socket, reply))

        {:error, reason} ->
          put_flash(socket, :error, refusal(reason))
      end
    else
      _ -> socket
    end
  end

  defp thread_event("delete", %{"id" => id}, socket) do
    with {:ok, reply} <- own_reply(socket, id) do
      case Chat.delete_message(socket.assigns.current_scope, reply.id) do
        {:ok, _reply} -> socket
        {:error, reason} -> put_flash(socket, :error, refusal(reason))
      end
    else
      _ -> socket
    end
  end

  defp thread_event("follow", _params, socket) do
    case Chat.follow_thread(socket.assigns.current_scope, socket.assigns.thread.parent.id) do
      :ok -> put_thread(socket, following?: true)
      _ -> socket
    end
  end

  defp thread_event("unfollow", _params, socket) do
    case Chat.unfollow_thread(socket.assigns.current_scope, socket.assigns.thread.parent.id) do
      :ok -> put_thread(socket, following?: false)
      _ -> socket
    end
  end

  defp thread_event("load_newer", _params, %{assigns: %{thread: %{latest?: false} = t}} = socket) do
    case Chat.list_replies_after(socket.assigns.current_scope, t.parent, t.newest_id || 0) do
      {:ok, [_ | _] = replies, more?} ->
        socket
        |> stream(:thread_replies, Enum.map(replies, &entry(socket, &1)), [])
        |> put_thread(latest?: not more?, newest_id: List.last(replies).id)

      _ ->
        put_thread(socket, latest?: true)
    end
  end

  # Typing in the reply box tells those with this thread open, at most once
  # every two seconds, whatever the page sends.
  defp thread_event("typing", _params, %{assigns: %{thread: thread}} = socket) do
    now = System.monotonic_time(:millisecond)
    last = thread.typing_sent_at

    if is_nil(last) or now - last >= @typing_every_ms do
      Chat.typing(socket.assigns.current_scope, socket.assigns.room, thread.parent)
      put_thread(socket, typing_sent_at: now)
    else
      socket
    end
  end

  # A reaction on the thread's parent or one of its replies.
  defp thread_event("react", %{"id" => id, "key" => key}, socket) when is_binary(key) do
    %{current_scope: scope, room: room, thread: thread} = socket.assigns

    found =
      with {:error, _} <- MessageEvents.message_here(scope, room, id, {:thread, thread.parent.id}) do
        if to_string(id) == to_string(thread.parent.id),
          do: MessageEvents.message_here(scope, room, id),
          else: {:error, :not_found}
      end

    with {:ok, message} <- found,
         {:ok, _change, _message} <- Chat.toggle_reaction(scope, message.id, key) do
      socket
    else
      {:error, reason} when reason in [:too_fast, :archived, :not_joined] ->
        put_flash(socket, :error, TechatWeb.ReactionComponents.refusal(reason))

      _ ->
        socket
    end
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  defp thread_event(_action, _params, socket), do: socket

  # An event's reply id: the acting member's own reply in the open thread.
  defp own_reply(socket, id) do
    %{current_scope: scope, room: room, thread: thread} = socket.assigns
    MessageEvents.own_message(scope, room, id, {:thread, thread.parent.id})
  end

  defp not_editing(socket, id),
    do: put_thread(socket, editing: Map.delete(socket.assigns.thread.editing, id))

  defp put_thread(socket, changes),
    do: assign(socket, :thread, Map.merge(socket.assigns.thread, Map.new(changes)))

  ## Live updates

  # Someone typing a reply: shown in that thread's panel only, never by the
  # room's composer, and never the member's own other windows.
  defp handle_info({:thread_typing, parent_id, member_id, name}, socket) do
    if open?(socket, parent_id) and member_id != socket.assigns.current_scope.member.id do
      Process.send_after(self(), :thread_typing_expire, @typing_ms + 100)
      until = System.monotonic_time(:millisecond) + @typing_ms
      typing = Map.put(socket.assigns.thread.typing, member_id, {name, until})
      {:halt, put_thread(socket, typing: typing)}
    else
      {:halt, socket}
    end
  end

  defp handle_info(:thread_typing_expire, %{assigns: %{thread: %{typing: typing}}} = socket) do
    now = System.monotonic_time(:millisecond)
    typing = for {id, {_name, until} = v} <- typing, until > now, into: %{}, do: {id, v}
    {:halt, put_thread(socket, typing: typing)}
  end

  defp handle_info(:thread_typing_expire, socket), do: {:halt, socket}

  defp handle_info({:reply_created, reply}, socket) do
    if open?(socket, reply.parent_id) and not socket.assigns.thread.latest? do
      # Not after a gap: "Load newer replies" brings it.
      {:halt, socket}
    else
      reply_created(reply, socket)
    end
  end

  defp handle_info({event, reply}, socket) when event in [:reply_updated, :reply_deleted] do
    if open?(socket, reply.parent_id) and shown?(socket.assigns.thread, reply),
      do: {:halt, stream_insert(socket, :thread_replies, entry(socket, reply))},
      else: {:halt, socket}
  end

  # The parent was pinned or unpinned; the room's list and header also hear it.
  defp handle_info({:pins_changed, id}, socket) do
    if open?(socket, id) do
      %{current_scope: scope, room: room} = socket.assigns

      case Chat.get_thread(scope, room, id) do
        {:ok, parent} -> {:cont, put_thread(socket, parent: parent)}
        _ -> {:cont, socket}
      end
    else
      {:cont, socket}
    end
  end

  # The parent's count, latest replier, text or removal changed; the room's
  # list also hears it, so the hook lets it through.
  defp handle_info({event, message}, socket)
       when event in [:thread_changed, :message_updated, :message_deleted] do
    if open?(socket, message.id) do
      parent = %{message | room: socket.assigns.room}
      {:cont, put_thread(socket, parent: parent)}
    else
      {:cont, socket}
    end
  end

  # Someone reacted to the parent or a reply on screen; the room's list hears
  # it too. A reply being edited keeps its form (`entry/3`).
  defp handle_info({:reactions_changed, message}, socket) do
    cond do
      open?(socket, message.id) ->
        {:cont, put_thread(socket, parent: %{message | room: socket.assigns.room})}

      open?(socket, message.parent_id) and shown?(socket.assigns.thread, message) ->
        {:cont, stream_insert(socket, :thread_replies, entry(socket, message))}

      true ->
        {:cont, socket}
    end
  end

  defp handle_info(_message, socket), do: {:cont, socket}

  defp reply_created(reply, socket) do
    if open?(socket, reply.parent_id) do
      read(socket, socket.assigns.thread.parent)

      typing = Map.delete(socket.assigns.thread.typing, reply.author_id)

      {:halt,
       socket
       |> stream_insert(:thread_replies, entry(socket, reply))
       |> put_thread(
         newest_id: max(socket.assigns.thread.newest_id || 0, reply.id),
         typing: typing
       )}
    else
      {:halt, socket}
    end
  end

  # A thread opened part way through holds only some replies; a change to one
  # that is not on screen is not drawn.
  defp shown?(%{latest?: true}, _reply), do: true
  defp shown?(%{newest_id: newest}, reply), do: reply.id <= (newest || 0)

  defp open?(%{assigns: %{thread: %{parent: %{id: id}}}}, id), do: true
  defp open?(_socket, _id), do: false

  defp first_error(changeset) do
    case changeset.errors do
      [{_field, error} | _] -> TechatWeb.CoreComponents.translate_error(error)
      [] -> "The reply was not sent. Try again."
    end
  end

  defp refusal(reason) do
    cond do
      MessageFiles.refusal?(reason) -> UploadComponents.refusal(reason)
      match?({:not_allowed, _}, reason) -> TechatWeb.WorkComponents.refusal(reason)
      reason in [:one_agent, :agent_not_in_room] -> TechatWeb.WorkComponents.refusal(reason)
      true -> plain_refusal(reason)
    end
  end

  defp plain_refusal(:too_fast),
    do: "You are posting too fast. Wait a few seconds and send again."

  defp plain_refusal(:archived), do: "This room is archived, so it is read-only."
  defp plain_refusal(:not_joined), do: "Join this room to reply in its threads."

  defp plain_refusal(_),
    do: "That is not there any more. Reload the page to see the thread as it is now."
end
