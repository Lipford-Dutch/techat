defmodule TechatWeb.MentionsLive do
  @moduledoc """
  The mentions page: messages that mention you, newest first, a page at a
  time, each opening its room at that message. Only from rooms you still
  belong to. Live: a new mention arrives at the top (the sidebar hook,
  `TechatWeb.RoomsSidebar`, passes it on, with the member's reads). A
  mention not read yet carries "New"; opening one marks it read, and "Mark
  all read" marks them all.
  """
  use TechatWeb, :live_view

  alias Techat.Chat
  alias Techat.Chat.Room
  alias TechatWeb.Times

  @impl true
  def mount(_params, _session, socket) do
    {zone, clock} =
      if connected?(socket),
        do: Times.from_connect_params(get_connect_params(socket)),
        else: Times.from_connect_params(nil)

    {:ok,
     socket
     |> assign(page_title: "Mentions", zone: zone, clock: clock, oldest_id: nil, more?: false)
     |> assign(mentions_listener: true, unread: %{}, empty?: false)
     |> stream_configure(:mentions, dom_id: &"mention-#{&1.message.id}")
     |> load_page(nil)}
  end

  defp load_page(socket, before) do
    scope = socket.assigns.current_scope

    case Chat.list_mentions(scope, before: before) do
      {:ok, messages, more?} ->
        unread = Chat.unread_mention_ids(scope, Enum.map(messages, & &1.id))

        socket
        |> stream(:mentions, Enum.map(messages, &entry(&1, unread)))
        |> remember_unread(messages, unread)
        |> assign(more?: more?, oldest_id: List.last(messages) && List.last(messages).id)
        |> assign(empty?: is_nil(before) and messages == [])

      {:error, _} ->
        socket
    end
  end

  # A row: the message and whether it is new to the member.
  defp entry(message, unread), do: %{id: message.id, message: message, new?: message.id in unread}

  # The unread mentions on the page, by id, so a read can redraw just them.
  defp remember_unread(socket, messages, unread) do
    found = for m <- messages, m.id in unread, into: %{}, do: {m.id, m}
    assign(socket, unread: Map.merge(socket.assigns.unread, found))
  end

  # Asks again which of the page's unread mentions are still unread, and
  # redraws those that are not.
  defp recheck_unread(%{assigns: %{unread: unread}} = socket) when unread == %{}, do: socket

  defp recheck_unread(socket) do
    still = Chat.unread_mention_ids(socket.assigns.current_scope, Map.keys(socket.assigns.unread))
    {keep, read} = Map.split_with(socket.assigns.unread, fn {id, _} -> id in still end)

    read
    |> Map.values()
    |> Enum.reduce(socket, &stream_insert(&2, :mentions, entry(&1, still)))
    |> assign(unread: keep)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rooms={@sidebar_rooms}
      threads_unread={@sidebar_threads_unread}
      sidebar={@sidebar}
      presence={@presence}
      update_ready={@update_ready?}
      current_page={:mentions}
    >
      <:header>
        <h1 class="text-title font-semibold">Mentions</h1>
      </:header>
      <div :if={@unread != %{}} class="flex justify-end">
        <button
          id="mark-all-read"
          type="button"
          class="btn btn-sm"
          phx-click="mark_all_read"
          title="Marks each room read up to its newest mention."
        >
          Mark all read
        </button>
      </div>
      <p :if={@empty?} id="no-mentions" class={empty_state_class()}>
        Nobody has mentioned you yet. When someone writes @ and your name, it shows here.
        <%= if @current_scope.member.role != "guest" do %>
          <.link id="mentions-browse" navigate={~p"/rooms"} class="text-primary underline">Browse rooms</.link>
          to join more conversations.
        <% end %>
      </p>
      <ol
        id="mentions"
        phx-update="stream"
        class="divide-y divide-line"
        aria-label="Messages that mention you"
      >
        <li
          :for={{dom_id, %{message: message} = row} <- @streams.mentions}
          id={dom_id}
          data-new={row.new? && "true"}
          class="rounded-md bg-base-100 px-3 py-3 transition-colors duration-150 hover:bg-base-200/70"
        >
          <div class="message-measure space-y-1">
            <div class="flex flex-wrap items-baseline gap-x-2">
              <span :if={row.new?} class="mention-new text-meta font-medium text-primary">New</span>
              <.member_name member={message.author} class="text-author font-semibold" />
              <span
                class="min-w-0 max-w-full truncate text-meta font-medium text-ink-muted"
                title={room_label(message.room, @current_scope)}
              >
                in {room_label(message.room, @current_scope)}
              </span>
              <time
                datetime={Times.iso(message.inserted_at)}
                title={Times.full(message.inserted_at, @zone, @clock)}
                class="text-meta font-medium text-ink-muted"
              >
                {Times.short(message.inserted_at, @zone, @clock)}
              </time>
            </div>
            <TechatWeb.MessageComponents.message_body message={message} scope="mention" />
            <.link
              navigate={open_path(message)}
              phx-click={row.new? && "open"}
              phx-value-id={message.id}
              class="block max-w-full truncate text-meta font-medium text-primary underline pointer-coarse:py-1"
              title={"Open in #{room_label(message.room, @current_scope)}"}
            >
              Open in {room_label(message.room, @current_scope)}
            </.link>
          </div>
        </li>
      </ol>
      <p :if={@more?} class="text-center">
        <button
          id="load-older-mentions"
          type="button"
          class="btn btn-ghost btn-sm"
          phx-click="load_older"
        >
          Load older mentions
        </button>
      </p>
    </Layouts.app>
    """
  end

  # A reply opens its thread at that reply; anything else, the room at that message.
  defp open_path(%{parent_id: nil} = message),
    do: ~p"/rooms/#{message.room.slug}?at=#{message.id}"

  defp open_path(message),
    do: ~p"/rooms/#{message.room.slug}/threads/#{message.parent_id}?#{[at: message.id]}"

  defp room_label(%Room{kind: "direct"} = room, scope), do: Room.label(room, scope.member.id)
  defp room_label(%Room{name: name}, _scope), do: name

  @impl true
  def handle_info({:room_activity, :created, %{message_id: id}}, socket) do
    scope = socket.assigns.current_scope

    case Chat.get_mention(scope, id) do
      {:ok, message} ->
        unread = Chat.unread_mention_ids(scope, [message.id])

        {:noreply,
         socket
         |> stream_insert(:mentions, entry(message, unread), at: 0)
         |> remember_unread([message], unread)
         |> assign(empty?: false)}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  # The member read a room or a thread, here or on another page.
  def handle_info({:read, _room_id, _message_id}, socket), do: {:noreply, recheck_unread(socket)}
  def handle_info(:threads_changed, socket), do: {:noreply, recheck_unread(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_event("mark_all_read", _params, socket) do
    Chat.mark_mentions_read(socket.assigns.current_scope)
    {:noreply, recheck_unread(socket)}
  end

  # Opening a mention marks it read; the link goes on to it.
  def handle_event("open", %{"id" => id}, socket) do
    Chat.mark_mention_read(socket.assigns.current_scope, id)
    {:noreply, socket}
  end

  def handle_event("load_older", _params, %{assigns: %{more?: true, oldest_id: id}} = socket)
      when is_integer(id) do
    {:noreply, load_page(socket, id)}
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}
end
