defmodule TechatWeb.MentionsLive do
  @moduledoc """
  The mentions page: messages that mention you, newest first, a page at a
  time, each opening its room at that message. Only from rooms you still
  belong to.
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
     |> stream_configure(:mentions, dom_id: &"mention-#{&1.id}")
     |> load_page(nil)}
  end

  defp load_page(socket, before) do
    case Chat.list_mentions(socket.assigns.current_scope, before: before) do
      {:ok, messages, more?} ->
        socket
        |> stream(:mentions, messages)
        |> assign(more?: more?, oldest_id: List.last(messages) && List.last(messages).id)
        |> assign(empty?: is_nil(before) and messages == [])

      {:error, _} ->
        socket
    end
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
      <p :if={@empty?} id="no-mentions" class="text-body text-ink-muted">
        Nobody has mentioned you yet. When someone writes @ and your name, it shows here.
      </p>
      <ol
        id="mentions"
        phx-update="stream"
        class="divide-y divide-line"
        aria-label="Messages that mention you"
      >
        <li
          :for={{dom_id, message} <- @streams.mentions}
          id={dom_id}
          class="space-y-1 rounded-md bg-base-100 px-3 py-3 transition-colors duration-150 hover:bg-base-200/70"
        >
          <div class="flex flex-wrap items-baseline gap-x-2">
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
          <div class="message-body text-body break-words">
            {Phoenix.HTML.raw(Techat.Chat.Mentions.html(message))}
          </div>
          <.link
            navigate={open_path(message)}
            class="block max-w-full truncate text-meta font-medium text-primary underline pointer-coarse:py-1"
            title={"Open in #{room_label(message.room, @current_scope)}"}
          >
            Open in {room_label(message.room, @current_scope)}
          </.link>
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
  def handle_event("load_older", _params, %{assigns: %{more?: true, oldest_id: id}} = socket)
      when is_integer(id) do
    {:noreply, load_page(socket, id)}
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}
end
