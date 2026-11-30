defmodule TechatWeb.RoomLive do
  @moduledoc """
  A room: its history, newest at the bottom, older pages loading as you
  scroll up, live messages, and the composer. On
  `/rooms/:slug/threads/:message_id` the thread panel (`TechatWeb.ThreadPanel`)
  opens beside it. Every action calls `Techat.Chat`, which checks access;
  this module only keeps the page.
  """
  use TechatWeb, :live_view

  alias Techat.Chat
  alias TechatWeb.{FormParams, MessageEntries, MessageEvents, ThreadPanel, Times}

  import TechatWeb.ThreadComponents

  @impl true
  def mount(%{"slug" => slug}, _session, socket) do
    scope = socket.assigns.current_scope

    case Chat.get_room(scope, slug) do
      {:ok, room} ->
        zone = if connected?(socket), do: Times.zone(get_connect_params(socket)["time_zone"])

        if connected?(socket) do
          :ok = Chat.subscribe_room(scope, room)
          Chat.mark_viewed(scope, room)
        end

        {:ok,
         socket
         |> assign(zone: zone || "Etc/UTC", composer_error: nil, editing_ids: MapSet.new())
         |> assign(composer: to_form(Chat.change_message(), as: :message))
         |> assign_room(room)
         |> load_history()
         |> ThreadPanel.attach()}

      {:error, :not_found} ->
        raise TechatWeb.NotFoundError
    end
  end

  # The thread panel's hook opens or closes the thread for the URL.
  @impl true
  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  defp assign_room(socket, room) do
    scope = socket.assigns.current_scope

    assign(socket,
      room: room,
      page_title: room.name,
      member?: Chat.member?(scope, room),
      can_post?: Chat.can_post?(scope, room),
      can_manage?: Chat.can_manage?(scope, room),
      addable: Chat.list_addable_members(scope, room),
      rename_form: to_form(Chat.change_rename(room), as: :room)
    )
  end

  # The newest page, or, for a client that reconnects holding messages, the
  # page up to its newest one and everything it missed since.
  defp load_history(socket) do
    %{current_scope: scope, room: room, zone: zone} = socket.assigns

    result =
      case get_connect_params(socket) do
        %{"last_message_id" => last_id} when last_id not in [nil, ""] ->
          Chat.catch_up(scope, room, last_id)

        _ ->
          Chat.list_messages(scope, room)
      end

    # Access can end between finding the room and reading it.
    {messages, more?} =
      case result do
        {:ok, messages, more?} -> {messages, more?}
        {:error, _} -> raise TechatWeb.NotFoundError
      end

    socket
    |> assign(oldest: List.first(messages), newest: List.last(messages), more?: more?)
    |> stream(:messages, MessageEntries.build(messages, nil, zone),
      reset: true,
      dom_id: &"message-#{&1.id}"
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rooms={@sidebar_rooms}
      threads_unread={@sidebar_threads_unread}
      current_room_id={@room.id}
      fill
    >
      <.room_header
        room={@room}
        member?={@member?}
        can_post?={@can_post?}
        can_manage?={@can_manage?}
        addable={@addable}
        rename_form={@rename_form}
      />

      <div
        id="message-scroller"
        class="min-h-0 flex-1 overflow-y-auto px-2 py-2 sm:px-4"
        phx-hook=".MessageList"
        data-more={to_string(@more?)}
        data-oldest={@oldest && @oldest.id}
        data-newest={@newest && @newest.id}
      >
        <p :if={@more?} class="py-2 text-center text-meta font-medium text-ink-muted">
          <button type="button" class="btn btn-ghost btn-xs" phx-click="load_older">
            Load older messages
          </button>
        </p>
        <p
          :if={!@more?}
          id="room-start"
          class="px-3 py-4 text-meta font-medium text-ink-muted"
        >
          This is the start of {@room.name}.
        </p>
        <ol id="messages" phx-update="stream" data-room-id={@room.id} aria-label="Messages">
          <.message_group
            :for={{dom_id, entry} <- @streams.messages}
            id={dom_id}
            entry={entry}
            zone={@zone}
          >
            <.message
              message={entry.message}
              viewer_id={@current_scope.member.id}
              can_post={@can_post?}
              editing={entry.editing?}
              edit_form={entry.edit_form}
            >
              <:action :let={message}><.reply_action room={@room} message={message} /></:action>
              <:footer :let={message}>
                <.thread_footer room={@room} message={message} zone={@zone} />
              </:footer>
            </.message>
          </.message_group>
        </ol>
      </div>

      <%= cond do %>
        <% @can_post? -> %>
          <.composer form={@composer} room_name={@room.name} error={@composer_error} />
        <% @room.archived_at -> %>
          <p id="composer-closed" class="border-t border-line px-4 py-4 text-body text-ink-muted">
            This room is archived, so it is read-only.
          </p>
        <% true -> %>
          <div
            id="composer-closed"
            class="flex flex-wrap items-center gap-3 border-t border-line px-4 py-4"
          >
            <p class="text-body text-ink-muted">Join this room to post in it.</p>
            <button type="button" class="btn btn-primary btn-sm" phx-click="join">Join room</button>
          </div>
      <% end %>
      <:aside>
        <.thread_panel
          :if={@thread}
          thread={@thread}
          replies={@streams.thread_replies}
          room={@room}
          zone={@zone}
          viewer_id={@current_scope.member.id}
          can_post={@can_post?}
        />
      </:aside>
    </Layouts.app>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".MessageList">
      // Opens at the newest message, asks for older pages near the top, keeps
      // your place when they arrive, and follows new messages while you are
      // at the bottom.
      export default {
        mounted() {
          this.toBottom()
          this.el.addEventListener("scroll", () => {
            if (this.el.scrollTop < 200 && this.el.dataset.more === "true" && !this.loading) {
              this.loading = true
              this.pushEvent("load_older", {}, () => { this.loading = false })
            }
          })
        },
        beforeUpdate() {
          this.fromBottom = this.el.scrollHeight - this.el.scrollTop
          this.atBottom = this.fromBottom - this.el.clientHeight < 80
        },
        updated() {
          if (this.atBottom) this.toBottom()
          else this.el.scrollTop = this.el.scrollHeight - this.fromBottom
        },
        reconnected() { if (this.atBottom !== false) this.toBottom() },
        toBottom() { this.el.scrollTop = this.el.scrollHeight }
      }
    </script>
    """
  end

  attr :room, :map, required: true
  attr :member?, :boolean, required: true
  attr :can_post?, :boolean, required: true
  attr :can_manage?, :boolean, required: true
  attr :addable, :list, required: true
  attr :rename_form, :any, required: true

  defp room_header(assigns) do
    ~H"""
    <header class="border-b border-line px-4 py-3 sm:px-6">
      <div class="flex flex-wrap items-center gap-2">
        <h1 id="room-title" class="flex min-w-0 flex-1 items-center gap-2 text-title font-semibold">
          <span :if={@room.kind == "private"} class="text-ink-muted">
            <.icon name="hero-lock-closed" class="size-5" />
            <span class="sr-only">Private room:</span>
          </span>
          <span class="truncate">{@room.name}</span>
          <span :if={@room.archived_at} class="badge badge-ghost text-meta font-medium">
            archived
          </span>
        </h1>
        <button
          :if={!@member? and @room.kind == "open" and is_nil(@room.archived_at)}
          type="button"
          class="btn btn-primary btn-sm"
          phx-click="join"
        >
          Join room
        </button>
      </div>

      <details :if={@member? or @can_manage?} id="room-settings" class="mt-2">
        <summary class="cursor-pointer text-meta font-medium text-ink-muted">Room settings</summary>
        <div class="mt-3 space-y-4">
          <.form
            :if={@can_manage?}
            for={@rename_form}
            id="rename-form"
            phx-submit="rename"
            class="flex flex-wrap items-end gap-2"
          >
            <div class="min-w-0 flex-1">
              <.input field={@rename_form[:name]} type="text" label="Room name" required />
            </div>
            <button type="submit" class="btn btn-sm mb-2">Rename</button>
          </.form>

          <form
            :if={@room.kind == "private" and @can_post? and @addable != []}
            id="add-member-form"
            phx-submit="add_member"
            class="flex flex-wrap items-end gap-2"
          >
            <label class="min-w-0 flex-1">
              <span class="label mb-1">Add a member</span>
              <select name="member_id" class="select w-full">
                <option :for={member <- @addable} value={member.id}>{member.name}</option>
              </select>
            </label>
            <button type="submit" class="btn btn-sm">Add</button>
          </form>

          <div class="flex flex-wrap gap-2">
            <button
              :if={@can_manage? and is_nil(@room.archived_at)}
              type="button"
              class="btn btn-sm"
              phx-click="archive"
              data-confirm="Archive this room? It becomes read-only and leaves everyone's sidebar."
            >
              Archive room
            </button>
            <button
              :if={@can_manage? and @room.archived_at}
              type="button"
              class="btn btn-sm"
              phx-click="unarchive"
            >
              Unarchive room
            </button>
            <button
              :if={@member?}
              type="button"
              class="btn btn-sm"
              phx-click="leave"
              data-confirm={
                if @room.kind == "private",
                  do: "Leave this private room? Someone in it will have to add you back.",
                  else: "Leave this room?"
              }
            >
              Leave room
            </button>
          </div>
        </div>
      </details>
    </header>
    """
  end

  ## Messages

  @impl true
  def handle_event("send", params, socket) do
    %{current_scope: scope, room: room} = socket.assigns
    attrs = message_params(params)

    case Chat.create_message(scope, room, attrs) do
      {:ok, _message} ->
        # The message itself arrives through the room's topic, like everyone else's.
        {:noreply,
         socket
         |> assign(composer: to_form(Chat.change_message(), as: :message), composer_error: nil)
         |> push_event("composer:sent", %{})}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         assign(socket,
           composer: to_form(Map.put(changeset, :action, :insert), as: :message),
           composer_error: first_error(changeset)
         )}

      # The composer stays, with the text and the reason, even if the room
      # has just closed to this member.
      {:error, reason} ->
        {:noreply,
         assign(socket, composer: to_form(attrs, as: :message), composer_error: refusal(reason))}
    end
  end

  def handle_event("load_older", _params, %{assigns: %{more?: true, oldest: oldest}} = socket)
      when not is_nil(oldest) do
    %{current_scope: scope, room: room, zone: zone} = socket.assigns

    case Chat.list_messages(scope, room, before: oldest.id) do
      {:ok, [], _} ->
        {:noreply, assign(socket, more?: false)}

      {:ok, messages, more?} ->
        entries = MessageEntries.build(messages, nil, zone)

        # The message that was first on screen may now join the group above it.
        boundary = MessageEntries.entry(oldest, List.last(messages), zone)

        {:noreply,
         socket
         |> stream(:messages, Enum.reverse(entries), at: 0)
         |> stream_insert(:messages, boundary)
         |> assign(oldest: hd(messages), more?: more?)}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  def handle_event("load_older", _params, socket), do: {:noreply, socket}

  def handle_event("edit", %{"id" => id}, socket) do
    with {:ok, message} <- own_message_here(socket, id) do
      form = to_form(%{"body" => message.body}, as: :message)

      {:noreply,
       socket
       |> editing(message.id, true)
       |> put_entry(message, editing?: true, edit_form: form)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("cancel_edit", %{"id" => id}, socket) do
    case own_message_here(socket, id) do
      {:ok, message} -> {:noreply, socket |> editing(message.id, false) |> put_entry(message)}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("save_edit", %{"message_id" => id} = params, socket) do
    with {:ok, message} <- own_message_here(socket, id) do
      case Chat.update_message(socket.assigns.current_scope, message.id, message_params(params)) do
        {:ok, _message} ->
          {:noreply, editing(socket, message.id, false)}

        {:error, %Ecto.Changeset{} = changeset} ->
          form = to_form(Map.put(changeset, :action, :update), as: :message)
          {:noreply, put_entry(socket, message, editing?: true, edit_form: form)}

        {:error, reason} ->
          {:noreply, put_flash(socket, :error, refusal(reason))}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    with {:ok, message} <- own_message_here(socket, id) do
      case Chat.delete_message(socket.assigns.current_scope, message.id) do
        {:ok, _message} -> {:noreply, socket}
        {:error, reason} -> {:noreply, put_flash(socket, :error, refusal(reason))}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  ## The room

  def handle_event("join", _params, socket) do
    case Chat.join_room(socket.assigns.current_scope, socket.assigns.room.id) do
      {:ok, room} -> {:noreply, assign_room(socket, room)}
      {:error, reason} -> {:noreply, put_flash(socket, :error, refusal(reason))}
    end
  end

  def handle_event("leave", _params, socket) do
    case Chat.leave_room(socket.assigns.current_scope, socket.assigns.room.id) do
      {:ok, room} ->
        {:noreply,
         socket
         |> put_flash(:info, "You left #{room.name}.")
         |> push_navigate(to: ~p"/")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, refusal(reason))}
    end
  end

  def handle_event("rename", params, socket) do
    attrs = FormParams.fields(params, "room")

    case Chat.rename_room(socket.assigns.current_scope, socket.assigns.room.id, attrs) do
      {:ok, room} ->
        {:noreply, socket |> assign_room(room) |> put_flash(:info, "Room renamed.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, rename_form: to_form(changeset, as: :room))}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, refusal(reason))}
    end
  end

  def handle_event("archive", _params, socket) do
    room_action(socket, &Chat.archive_room/2, "Room archived. It is read-only now.")
  end

  def handle_event("unarchive", _params, socket) do
    room_action(socket, &Chat.unarchive_room/2, "Room unarchived.")
  end

  def handle_event("add_member", %{"member_id" => member_id}, socket) do
    case Chat.add_member(socket.assigns.current_scope, socket.assigns.room.id, member_id) do
      {:ok, member} ->
        {:noreply,
         socket
         |> assign_room(socket.assigns.room)
         |> put_flash(:info, "#{member.name} was added to the room.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, refusal(reason))}
    end
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp room_action(socket, fun, done) do
    case fun.(socket.assigns.current_scope, socket.assigns.room.id) do
      {:ok, room} -> {:noreply, socket |> assign_room(room) |> put_flash(:info, done)}
      {:error, reason} -> {:noreply, put_flash(socket, :error, refusal(reason))}
    end
  end

  ## Live updates

  @impl true
  def handle_info({:message_created, message}, socket) do
    %{newest: newest, zone: zone} = socket.assigns

    if newest && message.id <= newest.id do
      {:noreply, socket}
    else
      entry = MessageEntries.entry(message, newest, zone)

      {:noreply,
       socket
       |> stream_insert(:messages, entry)
       |> assign(newest: message, oldest: socket.assigns.oldest || message)}
    end
  end

  def handle_info({event, message}, socket)
      when event in [:message_updated, :message_deleted] do
    if loaded?(socket, message),
      do: {:noreply, put_entry(socket, message)},
      else: {:noreply, socket}
  end

  # A parent's reply count or latest replier changed. A message being edited
  # keeps its form; it is redrawn from the database when the edit ends.
  def handle_info({:thread_changed, parent}, socket) do
    if loaded?(socket, parent) and not MapSet.member?(socket.assigns.editing_ids, parent.id),
      do: {:noreply, put_entry(socket, parent)},
      else: {:noreply, socket}
  end

  def handle_info({:room_updated, room}, socket), do: {:noreply, recheck(socket, room)}

  def handle_info({:member_left, member_id}, socket) do
    if member_id == socket.assigns.current_scope.member.id,
      do: {:noreply, recheck(socket, socket.assigns.room)},
      else: {:noreply, socket}
  end

  # After a change to the room or its members: keep the page while the member
  # may still read the room, else stop listening and leave.
  defp recheck(socket, room) do
    if Chat.can_read?(socket.assigns.current_scope, room) do
      assign_room(socket, room)
    else
      Chat.unsubscribe_room(room)
      push_navigate(socket, to: ~p"/")
    end
  end

  # An event's message id, through the helper the thread panel shares.
  defp own_message_here(socket, id) do
    MessageEvents.own_message(socket.assigns.current_scope, socket.assigns.room, id)
  end

  # Puts a message's entry back in the stream, laid out against the message before it.
  defp put_entry(socket, message, extra \\ []) do
    %{current_scope: scope, zone: zone} = socket.assigns
    previous = Chat.previous_message(scope, message)
    entry = MessageEntries.entry(message, previous, zone, Map.new(extra))
    stream_insert(socket, :messages, entry)
  end

  defp editing(socket, id, true), do: update(socket, :editing_ids, &MapSet.put(&1, id))
  defp editing(socket, id, false), do: update(socket, :editing_ids, &MapSet.delete(&1, id))

  defp loaded?(%{assigns: %{oldest: %{id: oldest_id}}}, message), do: message.id >= oldest_id
  defp loaded?(_socket, _message), do: false

  defp message_params(params),
    do: %{"body" => Map.get(FormParams.fields(params, "message"), "body", "")}

  defp first_error(changeset) do
    case changeset.errors do
      [{_field, error} | _] -> TechatWeb.CoreComponents.translate_error(error)
      [] -> "The message was not sent. Try again."
    end
  end

  defp refusal(:last_member),
    do: "You are the last member. Archive the room instead of leaving it."

  defp refusal(:too_fast), do: "You are posting too fast. Wait a few seconds and send again."
  defp refusal(:archived), do: "This room is archived, so it is read-only."
  defp refusal(:not_joined), do: "Join this room to post in it."
  defp refusal(:not_allowed), do: "Only the room's creator or the owner can do that."
  defp refusal(:no_member), do: "That member cannot be added. Choose someone from the list."
  defp refusal(_), do: "That is not there any more. Reload the page to see the room as it is now."
end
