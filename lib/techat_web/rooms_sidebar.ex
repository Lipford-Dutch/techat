defmodule TechatWeb.RoomsSidebar do
  @moduledoc """
  A LiveView hook that keeps the sidebar: the member's rooms
  (`@sidebar_rooms`), their count of threads with unread replies
  (`@sidebar_threads_unread`), and in `@sidebar` their direct messages and
  unread counts. Once connected it listens on the member's own topic (room
  list, read state, followed threads) and on each of their rooms' activity
  topics. A new message arrives as a small signal and the count is adjusted
  here, with no database read; only an edit, a removal or a read it cannot
  account for, or a reply in a direct message's thread, fetches the counts
  again (two queries). It also puts the unread
  total in the page title. Every signed-in page passes `@sidebar_rooms`,
  `@sidebar_threads_unread` and `@sidebar` to `Layouts.app`. A page that
  also needs `:threads_changed` (`/threads`) assigns `threads_listener:
  true` and gets it too. `@sidebar` also holds `questions`, the count of
  questions waiting on the member, kept live from `:questions_changed`
  (a page that also needs it assigns `questions_listener: true`). A page
  that assigns `mentions_listener: true` (`/mentions`) also gets each new
  message that mentions the member, the member's reads and
  `:threads_changed`.
  """
  import Phoenix.Component, only: [assign: 3, assign: 2]
  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1]

  alias Techat.Chat

  def on_mount(:default, _params, _session, socket) do
    scope = socket.assigns.current_scope
    if connected?(socket), do: Chat.subscribe_my_rooms(scope)

    {:cont,
     socket
     |> assign(followed: [], latest: %{}, title_base: nil, title_set: nil)
     |> assign(:sidebar_threads_unread, Chat.unread_thread_count(scope))
     |> load_rooms()
     |> load_counts()
     |> load_questions()
     |> load_agents()
     |> attach_hook(:rooms_sidebar_events, :handle_event, &handle_event/3)
     |> attach_hook(:rooms_sidebar, :handle_info, &handle_info/2)
     |> attach_hook(:rooms_sidebar_title, :handle_params, &handle_params/3)}
  end

  @doc """
  Forgets a room's unread count on this page, for a page that has just
  marked it read itself. Unread replies in a direct message's threads stay
  (`threads` in `Techat.Chat.unread_counts/2`): the room does not show them.
  """
  def clear_room(socket, room_id) do
    counts =
      case socket.assigns.sidebar.counts do
        %{^room_id => %{threads: threads}} = counts ->
          %{counts | room_id => Map.put(threads, :threads, threads)}

        counts ->
          Map.delete(counts, room_id)
      end

    socket |> put_counts(counts) |> retitle()
  end

  ## Loading

  defp load_rooms(socket) do
    scope = socket.assigns.current_scope
    rooms = Chat.list_my_rooms(scope)
    direct = Chat.list_my_direct(scope)
    sidebar = Map.get(socket.assigns, :sidebar, %{counts: %{}})

    socket
    |> assign(:sidebar_rooms, rooms)
    |> assign(
      :sidebar,
      Map.merge(sidebar, %{direct: direct, levels: Chat.notification_levels(scope)})
    )
    |> follow(Enum.map(rooms ++ direct, & &1.id))
  end

  # Listens to the activity of exactly these rooms, once connected.
  defp follow(socket, room_ids) do
    if connected?(socket) do
      old = socket.assigns.followed
      Chat.unsubscribe_activity(old -- room_ids)
      added = Chat.subscribe_activity(socket.assigns.current_scope, room_ids -- old)
      assign(socket, :followed, (old -- (old -- room_ids)) ++ added)
    else
      socket
    end
  end

  defp load_counts(socket) do
    socket
    |> put_counts(Chat.unread_counts(socket.assigns.current_scope, reading: reading(socket)))
    |> retitle()
  end

  # The room on screen and how far the page has read it: the page writes its
  # marker every few seconds, so the database may still say less.
  defp reading(%{assigns: %{reading_room_id: id, read_upto: upto}})
       when is_integer(id) and is_integer(upto),
       do: {id, upto}

  defp reading(_socket), do: nil

  defp load_questions(socket) do
    count = Techat.Questions.count_waiting_on_me(socket.assigns.current_scope)
    assign(socket, :sidebar, Map.put(socket.assigns.sidebar, :questions, count))
  end

  defp load_agents(socket) do
    agents = Techat.Accounts.Agents.list_sidebar_agents(socket.assigns.current_scope)
    assign(socket, :sidebar, Map.put(socket.assigns.sidebar, :agents, agents))
  end

  defp put_counts(socket, counts) do
    direct_ids = MapSet.new(socket.assigns.sidebar.direct, & &1.id)
    totals = Map.values(counts)
    mentions = Enum.sum_by(totals, & &1.mentions)

    direct_unread =
      Enum.sum_by(counts, fn {id, c} ->
        if MapSet.member?(direct_ids, id), do: c.messages, else: 0
      end)

    sidebar =
      Map.merge(socket.assigns.sidebar, %{
        counts: counts,
        total: Enum.sum_by(totals, & &1.messages),
        mentions: mentions,
        # What wants a person's attention: mentions, and every direct message.
        attention: mentions + direct_unread
      })

    assign(socket, :sidebar, sidebar)
  end

  ## The page title

  defp handle_params(_params, _uri, socket), do: {:cont, retitle(socket)}

  # "(3) general": the unread total before the page's own title. A page that
  # set a new title since is taken as the new base.
  defp retitle(socket) do
    %{title_base: base, title_set: set} = socket.assigns
    current = socket.assigns[:page_title]
    base = if current == set, do: base, else: current

    title =
      case socket.assigns.sidebar.total do
        0 -> base
        total -> "(#{total}) #{base || "techat"}"
      end

    assign(socket, page_title: title, title_base: base, title_set: title)
  end

  ## Events

  defp handle_event("close_direct", %{"id" => id}, socket) do
    _ = Chat.close_direct(socket.assigns.current_scope, id)
    {:halt, socket |> load_rooms() |> load_counts()}
  end

  defp handle_event(_event, _params, socket), do: {:cont, socket}

  ## Live updates. `:halt` stops a message here, so the LiveView never sees it.

  defp handle_info(:rooms_changed, socket) do
    {:halt,
     socket
     |> assign(:sidebar_threads_unread, Chat.unread_thread_count(socket.assigns.current_scope))
     |> load_rooms()
     |> load_counts()
     |> load_questions()
     |> load_agents()}
  end

  defp handle_info(:questions_changed, socket) do
    socket = socket |> load_questions() |> load_agents()

    if socket.assigns[:questions_listener] || socket.assigns[:agents_listener],
      do: {:cont, socket},
      else: {:halt, socket}
  end

  defp handle_info({:work_changed, _id}, socket) do
    socket = load_agents(socket)

    if socket.assigns[:work_listener] || socket.assigns[:agents_listener],
      do: {:cont, socket},
      else: {:halt, socket}
  end

  defp handle_info(:agents_changed, socket) do
    socket = load_agents(socket)
    if socket.assigns[:agents_listener], do: {:cont, socket}, else: {:halt, socket}
  end

  defp handle_info(:threads_changed, socket) do
    socket =
      assign(
        socket,
        :sidebar_threads_unread,
        Chat.unread_thread_count(socket.assigns.current_scope)
      )

    # Reading a direct message's thread clears its part of the room's count.
    threads? = Enum.any?(socket.assigns.sidebar.counts, fn {_id, c} -> c[:threads] end)
    socket = if threads?, do: load_counts(socket), else: socket

    if socket.assigns[:threads_listener] || socket.assigns[:mentions_listener],
      do: {:cont, socket},
      else: {:halt, socket}
  end

  defp handle_info({:room_activity, :created, signal}, socket) do
    {:halt, socket} = created(signal, socket)

    if socket.assigns[:mentions_listener] &&
         socket.assigns.current_scope.member.id in signal.mention_ids,
       do: {:cont, socket},
       else: {:halt, socket}
  end

  # An edit or a removal changes the counts only where something is unread
  # or the edit mentions this member.
  defp handle_info({:room_activity, :changed, signal}, socket) do
    me = socket.assigns.current_scope.member.id

    if Map.has_key?(socket.assigns.sidebar.counts, signal.room_id) or me in signal.mention_ids,
      do: {:halt, load_counts(socket)},
      else: {:halt, socket}
  end

  # This member read a room, on this page or another of theirs.
  defp handle_info({:read, room_id, message_id}, socket) do
    {:halt, socket} = read(room_id, message_id, socket)
    if socket.assigns[:mentions_listener], do: {:cont, socket}, else: {:halt, socket}
  end

  defp handle_info(_message, socket), do: {:cont, socket}

  defp created(signal, socket) do
    me = socket.assigns.current_scope.member.id
    mentioned? = me in signal.mention_ids
    in_room? = Map.get(signal, :in_room, true)
    socket = bump_direct(socket, signal.room_id)

    cond do
      socket.assigns.sidebar.levels[signal.room_id] == "muted" or
          (socket.assigns.sidebar.levels[signal.room_id] == "mentions" and not mentioned?) ->
        {:halt, socket}

      signal.author_id == me ->
        {:halt, socket}

      # A reply only in a direct message's thread counts until that thread
      # is read, which the database knows best.
      not in_room? and direct?(socket, signal.room_id) ->
        {:halt, load_counts(socket)}

      # A reply only in its thread raises nothing here, unless it mentions
      # this member (see docs/PLAN.md, decision 56).
      not in_room? and not mentioned? ->
        {:halt, socket}

      # The room on screen marks it read itself.
      socket.assigns[:reading_room_id] == signal.room_id and in_room? ->
        {:halt, socket}

      true ->
        mention = if mentioned?, do: 1, else: 0

        counts =
          Map.update(
            socket.assigns.sidebar.counts,
            signal.room_id,
            %{messages: 1, mentions: mention},
            &%{&1 | messages: &1.messages + 1, mentions: &1.mentions + mention}
          )

        {:halt,
         socket
         |> assign(:latest, Map.put(socket.assigns.latest, signal.room_id, signal.message_id))
         |> put_counts(counts)
         |> retitle()}
    end
  end

  defp read(room_id, message_id, socket) do
    latest = socket.assigns.latest[room_id]

    cond do
      not Map.has_key?(socket.assigns.sidebar.counts, room_id) -> {:halt, socket}
      latest && latest <= message_id -> {:halt, clear_room(socket, room_id)}
      true -> {:halt, load_counts(socket)}
    end
  end

  defp direct?(socket, room_id), do: Enum.any?(socket.assigns.sidebar.direct, &(&1.id == room_id))

  defp bump_direct(socket, room_id) do
    case Enum.split_with(socket.assigns.sidebar.direct, &(&1.id == room_id)) do
      {[room], rest} ->
        assign(socket, :sidebar, Map.put(socket.assigns.sidebar, :direct, [room | rest]))

      _ ->
        socket
    end
  end
end
