defmodule TechatWeb.RoomLive do
  @moduledoc """
  A room or a direct message: its history, newest at the bottom, older pages
  loading as you scroll up, live messages, a "New" line where you left off,
  who is typing, the member list with who is here, and the composer. With
  the window focused and the list at its bottom, the room is marked read up
  to the newest message shown; opened at an older message (`?at=`, or the
  first unread when more than a page is unread), only once its end has been
  reached. Messages that arrive while the list is scrolled up stay unread.
  On `/rooms/:slug/threads/:message_id` the thread panel
  (`TechatWeb.ThreadPanel`) opens beside it. Every action calls
  `Techat.Chat`, which checks access; this module only keeps the page.

  In `general`, an owner or member who has not finished or dismissed it
  sees the getting-started strip under the room header
  (`Techat.Accounts.GettingStarted`).
  """
  use TechatWeb, :live_view

  alias Techat.Chat
  alias Techat.Accounts.GettingStarted
  alias TechatWeb.{FormParams, MessageEntries, MessageEvents, MessageFiles, ThreadPanel, Times}
  alias TechatWeb.{ReactionComponents, UploadComponents, WorkComponents}

  import TechatWeb.ThreadComponents
  import TechatWeb.WorkComponents, only: [work_status: 1, start_action: 1, agent_chooser: 1]

  # Someone who stops typing is shown as typing for this long (shorter in tests).
  @typing_ms Application.compile_env(:techat, :typing_ms, 5_000)
  # A page tells the room someone is typing at most this often (longer in
  # tests, so a slow machine cannot let a second signal through).
  @typing_every_ms Application.compile_env(:techat, :typing_every_ms, 2_000)
  # A focused page writes how far it has read at most this often.
  @read_flush_ms Application.compile_env(:techat, :read_flush_ms, 3_000)
  # Past this many members, `@` completion asks the server instead of
  # carrying the whole list in the page.
  @completion_inline_max 50

  @impl true
  def mount(%{"slug" => slug} = params, _session, socket) do
    scope = socket.assigns.current_scope

    case Chat.get_room(scope, slug) do
      {:ok, room} ->
        connect = if connected?(socket), do: get_connect_params(socket) || %{}, else: %{}
        {zone, clock} = Times.from_connect_params(connect)

        if connected?(socket) do
          Phoenix.PubSub.subscribe(Techat.PubSub, "links")
          Phoenix.PubSub.subscribe(Techat.PubSub, Techat.Link.room_topic(room.id))
          send(self(), :refresh_links)
          :ok = Chat.subscribe_room(scope, room)
          :ok = Chat.subscribe_typing(scope, room)
          Chat.mark_viewed(scope, room)
        end

        {:ok,
         socket
         |> assign(zone: zone, clock: clock, composer_error: nil, editing: %{})
         |> assign(composer: to_form(Chat.change_message(), as: :message))
         |> assign(
           chooser: nil,
           cairn: nil,
           sending_cairn?: false,
           members_error: nil,
           links: Techat.Link.Rooms.state(room)
         )
         |> MessageFiles.allow(:files)
         |> assign(focused?: connect["focused"] != false, typing: %{}, typing_sent_at: nil)
         |> assign(at_bottom?: connect["at_bottom"] != false, arrived: 0)
         |> assign(marked_id: nil, read_upto: nil, flush_timer: nil)
         |> assign(new_line_id: new_line(scope, room, connect["new_line_id"]))
         |> assign_room(room)
         |> assign_getting_started()
         # `?at=` opens the room's list at a message; on a thread's address it
         # belongs to the panel. Without it, more than a page unread opens
         # at the first of them, as `?at=` would.
         |> then(&load_history(&1, opening_at(&1, params)))
         |> assign_caught_up(connect["caught_up"])
         |> reopen_edits(connect["editing"])
         |> mark_read()
         |> flush_read()
         |> ThreadPanel.attach()}

      {:error, :not_found} ->
        raise TechatWeb.NotFoundError
    end
  end

  # The thread panel's hook opens or closes the thread for the URL.
  @impl true
  def handle_params(_params, _uri, socket), do: {:noreply, report_viewing(socket)}

  # Tells presence what this page shows, so no notification is sent about
  # what the member is looking at (`Techat.Push`).
  defp report_viewing(socket) do
    if connected?(socket) do
      %{current_scope: scope, room: room, thread: thread, focused?: focused?} = socket.assigns
      thread_id = if thread, do: thread.parent.id
      TechatWeb.Presence.set_viewing(scope.member.id, room.id, thread_id, focused?)
    end

    socket
  end

  defp assign_room(socket, room) do
    scope = socket.assigns.current_scope

    label =
      case Chat.room_label(scope, room) do
        {:ok, label} -> label
        {:error, _} -> room.name
      end

    members = Chat.list_room_members(scope, room)
    can_post? = Chat.can_post?(scope, room)
    full_member? = Techat.Chat.Access.full_member?(scope)

    socket
    |> assign(
      room: room,
      pins: Chat.list_pins(scope, room),
      room_label: label,
      page_title: label,
      member?: Chat.member?(scope, room),
      can_post?: can_post?,
      full_member?: full_member?,
      # A guest posts, replies and reacts, but does not pin or send to Cairn.
      can_pin?: can_post? and full_member?,
      can_manage?: Chat.can_manage?(scope, room),
      addable: Chat.list_addable_members(scope, room),
      room_members: members,
      startable_agents: Techat.Work.startable_agents(scope, room),
      rename_form: to_form(Chat.change_rename(room), as: :room)
    )
    |> assign_agents_active()
  end

  # The getting-started strip: only in `general`, for an owner or member
  # who has not finished or dismissed it. Its page listens for changes to
  # the facts behind the steps.
  defp assign_getting_started(socket) do
    %{current_scope: scope, room: room} = socket.assigns

    steps =
      if room.slug == "general" and room.kind != "direct",
        do: GettingStarted.steps(scope, socket.assigns[:session_token]),
        else: []

    if steps != [] and connected?(socket), do: GettingStarted.subscribe(scope)

    strip =
      if steps != [],
        do: %{steps: steps, open?: false, page: %{}, finished?: false}

    assign(socket, getting_started: strip)
  end

  # Reads the steps again, with what the page newly said of itself (that it
  # runs installed, or in the desktop app) added to what it said before.
  # Once every step is done the strip is finished for good, but stays on
  # this page until the person leaves it, so nothing moves under them;
  # dismissed in another tab, it goes.
  defp refresh_getting_started(
         %{assigns: %{getting_started: %{finished?: false} = strip}} = socket,
         said
       ) do
    page = Map.merge(strip.page, said)
    scope = socket.assigns.current_scope

    case GettingStarted.steps(scope, socket.assigns[:session_token], page) do
      [] ->
        assign(socket, getting_started: nil)

      steps ->
        finished? = Enum.all?(steps, & &1.done?)
        if finished?, do: GettingStarted.finish(scope)

        assign(socket,
          getting_started: %{strip | steps: steps, page: page, finished?: finished?}
        )
    end
  end

  defp refresh_getting_started(socket, _said), do: socket

  # When each agent in the member list was last active.
  defp assign_agents_active(socket) do
    ids = for m <- socket.assigns.room_members, agent?(m), do: m.id
    assign(socket, agents_active: Techat.Accounts.Agents.last_active(ids))
  end

  # The message the "New" line goes above, 0 for none: the first one by
  # someone else the member had not read when they opened the room. It is
  # settled once for the visit: a page that reconnects sends back the one it
  # was first shown, since by then the member has read on.
  defp new_line(scope, room, sent) do
    case sent && Chat.new_line(scope, room, sent) do
      {:ok, id} -> id
      _ -> Chat.first_unread_id(scope, room, Chat.last_read_id(scope, room) || 0) || 0
    end
  end

  # Where the list opens: the message `?at=` names on the room's own
  # address, else the first unread message when it is older than the newest
  # page, so the New line is in view and what was not seen is not read.
  defp opening_at(socket, params) do
    at = if socket.assigns.live_action == :show, do: params["at"]
    at || first_unread_beyond_page(socket)
  end

  # Only a member has unread messages: someone reading an open room they
  # have not joined opens it at its newest.
  defp first_unread_beyond_page(%{assigns: %{new_line_id: id, member?: true}} = socket)
       when is_integer(id) and id > 0 do
    %{current_scope: scope, room: room} = socket.assigns

    case Chat.list_messages_after(scope, room, id - 1, limit: Chat.messages_page_size()) do
      {:ok, _messages, true} -> to_string(id)
      _ -> nil
    end
  end

  defp first_unread_beyond_page(_socket), do: nil

  # Whether the member has seen the room to its end, so it may be marked
  # read: at once when it opens there, but not when it opens at an older
  # message, until the page says they have scrolled down (`caught_up`). A
  # page that reconnects says which it was.
  defp assign_caught_up(socket, "true"), do: assign(socket, caught_up?: true)
  defp assign_caught_up(socket, "false"), do: assign(socket, caught_up?: false)

  defp assign_caught_up(socket, _),
    do: assign(socket, caught_up?: is_nil(socket.assigns.focus_id))

  # The newest page; or, opened at a message (a search result or the mentions
  # page), the page up to it and what follows, or, when that message is too
  # far back for that, the page around it (which stops short of the newest
  # message); or, for a client that reconnects holding messages, the page up
  # to its newest one and everything it missed since. A client holding older
  # messages only (the "older messages" notice) gets back the page it held,
  # not the newest one.
  defp load_history(socket, at) do
    zone = socket.assigns.zone

    {messages, more?, focus_id, following?} =
      if at == :latest, do: newest_history(socket, nil), else: history(socket, at)

    socket
    |> assign(oldest: List.first(messages), newest: List.last(messages), more?: more?)
    |> assign(focus_id: focus_id, following?: following?)
    |> stream(:messages, with_new_line(MessageEntries.build(messages, nil, zone), socket),
      reset: true,
      dom_id: &"message-#{&1.id}"
    )
  end

  # `{messages, more?, focus_id, following?}`. The browser sends the messages
  # it holds on its first connection too (the page as first rendered), so `at`
  # is tried before them; it gives way only to a client that has since read
  # on past the page around that message.
  defp history(socket, at) do
    connect = get_connect_params(socket) || %{}
    held = held_id(connect["last_message_id"])
    at_page = is_binary(at) && page_at(socket, at)

    cond do
      at_page && covers?(at_page, held) -> at_page
      held && connect["following"] == false -> page_held(socket, held)
      true -> newest_history(socket, held)
    end
  end

  defp held_id(id) do
    case Techat.Accounts.parse_id(id) do
      {:ok, id} -> id
      _ -> nil
    end
  end

  # The page `at` opens, or nil when it names no message of this room.
  defp page_at(socket, at) do
    %{current_scope: scope, room: room} = socket.assigns

    with {:ok, around, older?, newer?} <- Chat.list_messages_around(scope, room, at) do
      focus_id = focus_in(around, at)
      {messages, more?} = Chat.catch_up(scope, room, at) |> page!()

      if focus_in(messages, at),
        do: {messages, more?, focus_id, true},
        else: {around, older?, focus_id, not newer?}
    else
      {:error, _} -> nil
    end
  end

  defp covers?({_messages, _more?, _focus_id, true}, _held), do: true
  defp covers?(_page, nil), do: true
  defp covers?({messages, _more?, _focus_id, false}, held), do: held <= List.last(messages).id

  # The page up to the newest message the client held, which stops short of
  # the newest in the room unless there is none after it.
  defp page_held(socket, held) do
    %{current_scope: scope, room: room} = socket.assigns
    {messages, more?} = Chat.list_messages(scope, room, before: held + 1) |> page!()
    {newer, _} = Chat.list_messages_after(scope, room, held, limit: 1) |> page!()
    {messages, more?, nil, newer == []}
  end

  defp newest_history(socket, held) do
    %{current_scope: scope, room: room} = socket.assigns

    page = if held, do: Chat.catch_up(scope, room, held), else: Chat.list_messages(scope, room)
    {messages, more?} = page!(page)
    {messages, more?, nil, true}
  end

  # Access can end between finding the room and reading it.
  defp page!({:ok, messages, more?}), do: {messages, more?}
  defp page!({:error, _}), do: raise(TechatWeb.NotFoundError)

  # The id `at` names, when that message is in the page.
  defp focus_in(messages, at) do
    with {:ok, id} <- Techat.Accounts.parse_id(at),
         true <- Enum.any?(messages, &(&1.id == id)) do
      id
    else
      _ -> nil
    end
  end

  # Every entry put on the page passes through here, so the "New" line
  # stays where it is when its message is drawn again, and so does an edit
  # in progress, form and all, whatever redraws its message.
  defp with_new_line(entries, socket) when is_list(entries),
    do: Enum.map(entries, &with_new_line(&1, socket))

  defp with_new_line(entry, socket) do
    entry = Map.put(entry, :new?, entry.id == socket.assigns.new_line_id)

    case Map.fetch(socket.assigns.editing, entry.id) do
      {:ok, form} when not entry.editing? -> %{entry | editing?: true, edit_form: form}
      _ -> entry
    end
  end

  # A page that reconnects says which of its messages had an edit open; each
  # that is still the member's own, on the page, opens again (its text comes
  # back from the browser's draft).
  defp reopen_edits(socket, ids) when is_list(ids) and length(ids) <= 50 do
    Enum.reduce(ids, socket, fn id, socket ->
      with {:ok, message} <- own_message_here(socket, id),
           true <- loaded?(socket, message) do
        socket |> editing(message.id, true, message) |> put_entry(message)
      else
        _ -> socket
      end
    end)
  end

  defp reopen_edits(socket, _ids), do: socket

  # With the window focused and the list at its bottom, the room is read up
  # to the newest message shown. The page keeps that in `read_upto` and
  # writes it at most every few seconds (`flush_read/1`), at once when the
  # window loses focus or the list leaves its bottom, and when the page
  # ends; the sidebar shows the room as read meanwhile.
  defp mark_read(
         %{assigns: %{focused?: true, caught_up?: true, at_bottom?: true, newest: newest}} =
           socket
       ) do
    if connected?(socket) do
      socket = assign(socket, reading_room_id: socket.assigns.room.id, arrived: 0)

      case newest do
        %{id: id} when id != socket.assigns.read_upto ->
          socket
          |> assign(read_upto: id)
          |> TechatWeb.RoomsSidebar.clear_room(socket.assigns.room.id)
          |> schedule_flush()

        _ ->
          socket
      end
    else
      socket
    end
  end

  defp mark_read(socket), do: assign(socket, reading_room_id: nil)

  defp schedule_flush(%{assigns: %{flush_timer: nil}} = socket),
    do: assign(socket, flush_timer: Process.send_after(self(), :flush_read, @read_flush_ms))

  defp schedule_flush(socket), do: socket

  # Writes the read marker if it moved since the last write. The page is
  # subscribed only because access was checked, and checks again on every
  # change to the room or its members, so no access query runs here; the
  # write itself touches only this member's own membership.
  defp flush_read(%{assigns: %{read_upto: upto, marked_id: marked}} = socket)
       when is_integer(upto) and upto != marked do
    Chat.mark_read(socket.assigns.current_scope, socket.assigns.room, upto)
    if socket.assigns.flush_timer, do: Process.cancel_timer(socket.assigns.flush_timer)
    assign(socket, marked_id: upto, flush_timer: nil)
  end

  defp flush_read(socket), do: assign(socket, flush_timer: nil)

  @impl true
  def terminate(_reason, socket) do
    if socket.assigns[:room], do: flush_read(socket)
    :ok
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
      current_room_id={@room.id}
      fill
    >
      <.room_header
        sidebar={@sidebar}
        threads_unread={@sidebar_threads_unread}
        level={Map.get(@sidebar.levels, @room.id, "all")}
        pins={@pins}
        room={@room}
        label={@room_label}
        members={@room_members}
        presence={@presence}
        agents_active={@agents_active}
        zone={@zone}
        clock={@clock}
        viewer_id={@current_scope.member.id}
        member?={@member?}
        can_post?={@can_post?}
        can_pin?={@can_pin?}
        can_manage?={@can_manage?}
        full_member?={@full_member?}
        addable={@addable}
        members_error={@members_error}
        rename_form={@rename_form}
        leave_confirm={leave_confirm(@room, @current_scope, @sidebar_rooms)}
      />

      <.getting_started :if={@getting_started} strip={@getting_started} />

      <div
        :if={@links.active != [] or @links.projects != [] or @links.activity != []}
        id="room-links"
        class="max-h-60 overflow-y-auto border-b border-line px-4 py-1 text-meta text-ink-muted"
      >
        <div :for={p <- @links.projects}>
          <% c = Enum.find(@links.active, &(&1.id == p.connection_id)) %>
          <a href={p.url} class="text-primary break-all" rel="noreferrer">
            {if c && p.preview, do: p.preview["title"], else: p.url}
          </a>
          <span :if={c && p.preview}>
            {p.preview["status"]}
            <span :if={p.preview["progress"]}>{p.preview["progress"]["done"]} of {p.preview[
              "progress"
            ]["total"]} done</span>
            · as of <.link_time iso={p.preview["as_of"]} zone={@zone} clock={@clock} />
          </span>
          <button
            :if={c && @can_pin?}
            class="btn btn-xs btn-ghost"
            phx-click="unlink_project"
            phx-value-key={c.key}
            phx-value-project={p.project_id}
            data-confirm="Unlink this Cairn project from this room?"
          >Unlink</button>
        </div>
        <details :if={@links.active != [] and @can_pin?}>
          <summary class="cursor-pointer">Link a Cairn project</summary>
          <form id="link-project" phx-submit="link_project" class="space-y-2 py-2">
            <p>
              Everyone who can read this room can see the project preview. The project team can see this room’s name.
            </p>
            <select name="key" aria-label="Connected app" class="select select-sm">
              <option :for={c <- @links.active} value={c.key}>{c.peer["origin"]}</option>
            </select>
            <input
              name="project"
              class="input input-sm"
              placeholder="Project ID or paste the project's address"
              aria-label="Project ID or paste the project's address"
              required
            />
            <button class="btn btn-sm">Link project</button>
          </form>
        </details>
        <details :if={@links.activity != []}>
          <summary class="cursor-pointer">Cairn activity ({length(@links.activity)})</summary>
          <p :for={a <- @links.activity}>
            <a href={a["url"]} rel="noreferrer" class="text-primary">{a["body"]}</a>
            · <.link_time iso={a["occurred_at"]} zone={@zone} clock={@clock} />
          </p>
        </details>
        <button
          :if={@thread && @can_pin? && @links.items != []}
          class="btn btn-xs"
          phx-click="cairn_form"
          phx-value-type="thread"
          phx-value-id={@thread.parent.id}
        >Send thread to Cairn…</button>
        <form
          :if={@cairn && @links.items != [] && @can_pin?}
          id="send-cairn"
          phx-submit="send_cairn"
          class="space-y-2 py-2"
        >
          <select name="project" class="select select-sm" aria-label="Project">
            <option :for={p <- @links.items} value={p.id}>{p.url}</option>
          </select>
          <select name="kind" class="select select-sm" aria-label="Item kind"><option value="card">
            Card
          </option><option value="todo">To-do</option></select>
          <input
            name="title"
            required
            class="input input-sm"
            aria-label="Title"
            placeholder="Item title"
          />
          <input
            name="target"
            class="input input-sm"
            aria-label="Target ID"
            placeholder="Column or list ID (optional)"
          />
          <button class="btn btn-sm" disabled={@sending_cairn?}>
            {if @sending_cairn?, do: "Sending…", else: "Send to Cairn"}
          </button>
          <button type="button" class="btn btn-sm btn-ghost" phx-click="close_cairn">Cancel</button>
        </form>
      </div>
      <div class="relative flex min-h-0 flex-1 flex-col">
        <div
          id="message-scroller"
          class="min-h-0 flex-1 overflow-y-auto px-2 py-2 sm:px-4"
          phx-hook=".MessageList"
          phx-drop-target={@can_post? && @uploads.files.ref}
          data-message-keys="room"
          data-composer="composer-body"
          data-more={to_string(@more?)}
          data-oldest={@oldest && @oldest.id}
          data-newest={@newest && @newest.id}
          data-focus={@focus_id}
          data-new-line={@new_line_id}
          data-caught-up={to_string(@caught_up?)}
        >
          <p :if={@more?} class="py-2 text-center text-meta font-medium text-ink-muted">
            <button type="button" class="btn btn-ghost btn-xs" phx-click="load_older" data-loads-older>
              Load older messages
            </button>
          </p>
          <p
            :if={!@more?}
            id="room-start"
            class="px-3 py-4 text-meta font-medium text-ink-muted"
          >
            This is the start of {@room_label}.
          </p>
          <%!-- The log is around the list, not on it: a role on the list
                itself would take its items' meaning away. --%>
          <div
            id="messages-log"
            phx-hook="LiveLog"
            role="log"
            aria-live="off"
            aria-relevant="additions"
            aria-label="Messages"
          >
            <%!-- One Tab stop, Up and Down between its messages
                  (assets/js/message_keys.js). --%>
            <ol id="messages" phx-update="stream" data-room-id={@room.id}>
              <.message_group
                :for={{dom_id, entry} <- @streams.messages}
                id={dom_id}
                entry={entry}
                zone={@zone}
                clock={@clock}
                viewer_id={@current_scope.member.id}
                keys
              >
                <.message
                  message={entry.message}
                  viewer_id={@current_scope.member.id}
                  can_post={@can_post?}
                  editing={entry.editing?}
                  edit_form={entry.edit_form}
                  answer_path={thread_path(@room, entry.message)}
                  permalink={
                    if(entry.message.parent_id,
                      do:
                        ~p"/rooms/#{@room.slug}/threads/#{entry.message.parent_id}?#{[at: entry.message.id]}",
                      else: ~p"/rooms/#{@room.slug}?#{[at: entry.message.id]}"
                    )
                  }
                >
                  <:action :let={message}>
                    <ReactionComponents.react_action
                      :if={@can_post?}
                      message={message}
                      viewer_id={@current_scope.member.id}
                    />
                    <button
                      :if={@can_pin? and is_nil(message.parent_id)}
                      type="button"
                      class={[
                        "btn btn-ghost btn-xs btn-square",
                        message.pinned_at && "text-primary"
                      ]}
                      phx-click={if message.pinned_at, do: "unpin", else: "pin"}
                      phx-value-id={message.id}
                      data-key-pin
                      aria-label={if message.pinned_at, do: "Unpin", else: "Pin"}
                      title={if message.pinned_at, do: "Unpin", else: "Pin"}
                    >
                      <.icon
                        name={if message.pinned_at, do: "hero-bookmark-solid", else: "hero-bookmark"}
                        class="size-4"
                      />
                    </button>
                    <button
                      :if={@can_pin? and @links.items != []}
                      class="btn btn-ghost btn-xs"
                      phx-click="cairn_form"
                      phx-value-id={message.id}
                      phx-value-type="message"
                    >Send to Cairn…</button>
                    <.reply_action room={@room} message={message} />
                    <.start_action :if={@startable_agents != []} message={message} />
                  </:action>
                  <:footer :let={message}>
                    <UploadComponents.attachments message={message} />
                    <ReactionComponents.reactions
                      message={message}
                      viewer_id={@current_scope.member.id}
                      can_react={@can_post?}
                    />
                    <.work_status
                      message={message}
                      viewer_id={@current_scope.member.id}
                      zone={@zone}
                      clock={@clock}
                    />
                    <.thread_footer room={@room} message={message} zone={@zone} clock={@clock} />
                  </:footer>
                </.message>
              </.message_group>
            </ol>
          </div>
          <p
            :if={!@following?}
            id="room-not-latest"
            class="flex flex-wrap items-center gap-2 px-3 py-4 text-meta font-medium text-ink-muted"
          >
            These are older messages.
            <button type="button" class="btn btn-ghost btn-xs" phx-click="load_newer">
              Load newer messages
            </button>
            <.link navigate={~p"/rooms/#{@room.slug}"} class="btn btn-ghost btn-xs">
              Go to the latest
            </.link>
          </p>
        </div>
        <button
          id="jump-to-latest"
          type="button"
          data-arrived={@arrived}
          hidden
          phx-mounted={Phoenix.LiveView.JS.ignore_attributes(["hidden"])}
          class="btn btn-sm absolute bottom-3 left-1/2 z-10 -translate-x-1/2 gap-1.5 rounded-full border border-line bg-base-100 px-3.5 text-meta font-semibold text-base-content shadow-md hover:border-line-strong hover:bg-base-200"
        >
          <.icon name="hero-arrow-down-micro" class="size-4 text-primary" />
          {jump_label(@arrived)}
        </button>
      </div>

      <.typing_line typing={@typing} />
      <.agent_chooser
        :if={@chooser && @chooser.place == :room && @can_post?}
        message={@chooser.message}
        agents={@startable_agents}
        error={@chooser.error}
      />
      <%= cond do %>
        <% @can_post? -> %>
          <.composer
            form={@composer}
            room_name={@room_label}
            error={@composer_error}
            members={mention_choices(@room_members, @current_scope.member.id)}
            search={search_completion?(@room_members)}
            drop_target={@uploads.files.ref}
            startable={Enum.map(@startable_agents, & &1.id)}
            draft={"#{@current_scope.member.id}:room:#{@room.id}"}
          >
            <:above><UploadComponents.chosen_files upload={@uploads.files} /></:above>
            <:beside><UploadComponents.attach_button upload={@uploads.files} /></:beside>
          </.composer>
          <UploadComponents.attach_form upload={@uploads.files} />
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
          label={@room_label}
          zone={@zone}
          clock={@clock}
          viewer_id={@current_scope.member.id}
          can_post={@can_post?}
          can_pin={@can_pin?}
          members={mention_choices(@room_members, @current_scope.member.id)}
          search={search_completion?(@room_members)}
          upload={@uploads.reply_files}
          startable={@startable_agents}
          chooser={@chooser && @chooser.place != :room && @chooser}
        />
      </:aside>
    </Layouts.app>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".MessageList">
      // Opens at the newest message (or at the one a search result or mention named,
      // or at the New line when more than a page is unread), asks for older
      // pages near the top, keeps your place when they arrive, and follows
      // new messages while you are at the bottom. It tells the server when
      // the list reaches its bottom or leaves it: away from it, what arrives
      // is not read, and the pill counts it.
      export default {
        mounted() {
          const target = this.el.dataset.focus && document.getElementById(`message-${this.el.dataset.focus}`)
          if (target && this.el.dataset.focus === this.el.dataset.newLine) {
            // The first unread: the New line at the top of the view, unmarked.
            target.scrollIntoView({block: "start"})
          } else if (target) {
            // Opened at a message (a search result, a mention): in view, marked for a moment.
            target.scrollIntoView({block: "center"})
            target.classList.add("search-hit")
            setTimeout(() => target.classList.remove("search-hit"), 3000)
          } else {
            this.toBottom()
          }
          // Read state follows whether this window has focus.
          // With the connection down there is no one to tell: joining again says it.
          this.onFocus = () => {
            this.pushEvent("window_focus", {focused: document.hasFocus() && !document.hidden}).catch(() => {})
          }
          window.addEventListener("focus", this.onFocus)
          window.addEventListener("blur", this.onFocus)
          document.addEventListener("visibilitychange", this.onFocus)
          this.jumpBtn = document.getElementById("jump-to-latest")
          this.onJump = () => {
            // A page of older messages: the newest are not loaded, so the pill
            // does what "Go to the latest" does.
            const latest = document.querySelector("#room-not-latest a")
            if (latest) return latest.click()
            const reduced = window.matchMedia("(prefers-reduced-motion: reduce)").matches
            this.el.scrollTo({top: this.el.scrollHeight, behavior: reduced ? "auto" : "smooth"})
          }
          this.jumpBtn?.addEventListener("click", this.onJump)
          this.atBottom = true
          this.updateJump()
          this.reportBottom()
          this.reportCaughtUp()
          this.el.addEventListener("scroll", () => {
            this.updateJump()
            this.reportBottom()
            this.reportCaughtUp()
            if (this.held && !this.liveSocket.isConnected()) this.held = this.placeNow()
            if (this.el.scrollTop < 200 && this.el.dataset.more === "true" && !this.loading) {
              this.loading = true
              // The log stays quiet while older messages arrive (LiveLog in app.js).
              document.getElementById("messages-log")?.dispatchEvent(new Event("techat:loading-older"))
              this.pushEvent("load_older", {}).catch(() => {}).then(() => { this.loading = false })
            }
          })
        },
        // Away from the bottom, the message at the top of the view stays put
        // whatever is added above or below it. Its bottom edge is the anchor:
        // the first message of a page loses its name and day line when older
        // ones join its group, which changes its top.
        beforeUpdate() { if (!this.held) this.place = this.placeNow() },
        updated() {
          if (!this.held) this.restore(this.place)
          this.updateJump()
          this.reportBottom()
          this.reportCaughtUp()
        },
        // A reconnect empties the list and fills it again, so the place is
        // the one taken while the connection was down.
        disconnected() { this.held ||= this.placeNow() },
        reconnected() {
          const place = this.held
          this.held = null
          if (place && !this.restore(place)) this.toBottom()
          this.updateJump()
          this.atBottom = null
          this.reportBottom()
          this.reportCaughtUp()
        },
        destroyed() {
          window.removeEventListener("focus", this.onFocus)
          window.removeEventListener("blur", this.onFocus)
          document.removeEventListener("visibilitychange", this.onFocus)
          this.jumpBtn?.removeEventListener("click", this.onJump)
        },
        // Shown 400px up, or as soon as something arrived while scrolled up.
        updateJump() {
          if (!this.jumpBtn) return
          const distance = this.el.scrollHeight - this.el.scrollTop - this.el.clientHeight
          const arrived = this.jumpBtn.dataset.arrived !== "0" && distance >= 80
          this.jumpBtn.hidden = distance <= 400 && !arrived
        },
        // Says when the list reaches its bottom or leaves it. A page that
        // reconnects says where it is in its join (app.js reads `atBottom`).
        reportBottom() {
          if (this.held) return
          const atBottom = this.el.scrollHeight - this.el.scrollTop - this.el.clientHeight < 80
          this.el.atBottom = atBottom
          if (atBottom === this.atBottom) return
          this.atBottom = atBottom
          this.pushEvent("at_bottom", {at_bottom: atBottom}).catch(() => { this.atBottom = null })
        },
        // A room opened at an older message is not read until its end is on
        // screen; the server says it now is (data-caught-up) in its answer.
        reportCaughtUp() {
          if (this.el.dataset.caughtUp !== "false" || this.reporting || this.held) return
          if (document.getElementById("room-not-latest")) return
          if (this.el.scrollHeight - this.el.scrollTop - this.el.clientHeight >= 80) return
          this.reporting = true
          this.pushEvent("caught_up", {}).catch(() => {}).then(() => { this.reporting = false })
        },
        // Where the view is: at the bottom, or at the message at its top.
        placeNow() {
          if (this.el.scrollHeight - this.el.scrollTop - this.el.clientHeight < 80) return {atBottom: true}
          const top = this.el.getBoundingClientRect().top
          const first = Array.from(this.el.querySelectorAll("#messages > li"))
            .find(li => li.getBoundingClientRect().bottom > top)
          return first && {id: first.id, bottom: first.getBoundingClientRect().bottom}
        },
        // Puts the view back there; false when that message is not on the page.
        restore(place) {
          const anchor = place?.id && document.getElementById(place.id)
          if (place?.atBottom) this.toBottom()
          else if (anchor) this.el.scrollTop += anchor.getBoundingClientRect().bottom - place.bottom
          return Boolean(place?.atBottom || anchor)
        },
        toBottom() { this.el.scrollTop = this.el.scrollHeight }
      }
    </script>
    """
  end

  attr :strip, :map, required: true

  # The getting-started strip (docs/DESIGN.md, "Getting started"): one line
  # with the count, Show and Dismiss; open, each step links to where it is
  # done and is ticked when it is true. The page's own height never changes
  # on its own: only Show and Dismiss do that.
  defp getting_started(assigns) do
    done = Enum.count(assigns.strip.steps, & &1.done?)
    assigns = assign(assigns, done: done, total: length(assigns.strip.steps))

    ~H"""
    <section
      id="getting-started"
      aria-labelledby="getting-started-heading"
      class="border-b border-line bg-base-200 px-4 py-1.5"
      phx-hook=".GettingStarted"
    >
      <span id="getting-started-desktop-app" phx-hook="DesktopApp" hidden></span>
      <div class="flex min-h-7 flex-wrap items-center gap-x-3 gap-y-1">
        <h2 id="getting-started-heading" class="min-w-0 flex-1 text-meta font-medium">
          <span class="font-semibold">Getting started:</span>
          <span id="getting-started-count" aria-live="polite">{@done} of {@total} done</span>
        </h2>
        <div class="flex shrink-0 items-center gap-1">
          <button
            id="getting-started-toggle"
            type="button"
            class="btn btn-ghost btn-xs"
            aria-expanded={to_string(@strip.open?)}
            aria-controls="getting-started-steps"
            phx-click="getting_started_toggle"
          >
            {if @strip.open?, do: "Hide", else: "Show"}
          </button>
          <button
            id="getting-started-dismiss"
            type="button"
            class="btn btn-ghost btn-xs"
            phx-click="getting_started_dismiss"
            data-confirm="Dismiss getting started? It will not come back."
          >
            Dismiss
          </button>
        </div>
      </div>
      <ol
        id="getting-started-steps"
        class={["space-y-1 pt-1 pb-1.5", !@strip.open? && "hidden"]}
        aria-label="Steps"
      >
        <li
          :for={step <- @strip.steps}
          id={"getting-started-#{step.key}"}
          data-done={to_string(step.done?)}
          class="flex items-center gap-2 text-body"
        >
          <.icon
            :if={step.done?}
            name="hero-check-circle-solid"
            class="size-5 shrink-0 text-success"
          />
          <span
            :if={!step.done?}
            class="size-5 shrink-0 rounded-full border-2 border-line-strong"
            aria-hidden="true"
          ></span>
          <.link navigate={step_path(step.key)} class="min-w-0 text-primary underline">
            {step.label}
          </.link>
          <span class="text-meta font-medium text-ink-muted">
            {if step.done?, do: "Done", else: "Not done yet"}
          </span>
        </li>
      </ol>
    </section>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".GettingStarted">
      // Only the browser knows whether techat is running as an installed app.
      const installed = () => window.matchMedia("(display-mode: standalone)").matches ||
        navigator.standalone === true

      export default {
        mounted() { this.report() },
        reconnected() { this.report() },
        report() {
          if (installed()) this.pushEvent("getting_started_installed", {}).catch(() => {})
        }
      }
    </script>
    """
  end

  defp step_path(:invite), do: ~p"/members"
  defp step_path(:agent), do: ~p"/agents?add=1"
  defp step_path(:notifications), do: ~p"/settings/notifications" <> "#this-device"
  defp step_path(:install), do: ~p"/settings/notifications" <> "#install"

  attr :sidebar, :map, required: true
  attr :threads_unread, :integer, required: true
  attr :room, :map, required: true
  attr :label, :string, required: true
  attr :members, :list, required: true
  attr :presence, :map, required: true
  attr :agents_active, :map, required: true, doc: "when each agent was last active, by id"
  attr :zone, :string, required: true
  attr :clock, :atom, default: :h24
  attr :viewer_id, :integer, required: true
  attr :member?, :boolean, required: true
  attr :can_post?, :boolean, required: true
  attr :can_pin?, :boolean, required: true
  attr :can_manage?, :boolean, required: true
  attr :full_member?, :boolean, required: true
  attr :addable, :list, required: true
  attr :members_error, :string, default: nil
  attr :pins, :list, required: true
  attr :level, :string, required: true
  attr :rename_form, :any, required: true

  # The bell's choices, most first, each with what it does there. A direct
  # message notifies each message already, so it has no Every message and
  # its other levels say so.
  @muted_hint "Nothing, except a question to you or the result of work you asked for."

  defp notification_levels(%{kind: "direct"}) do
    [
      {"all", "Default", "Notify me about every message."},
      {"mentions", "Mentions only", "Only mentions count as unread and notify."},
      {"muted", "Muted", @muted_hint}
    ]
  end

  defp notification_levels(_room) do
    [
      {"everything", "Every message", "Notify me about every message here."},
      {"all", "Default", "Notify me about mentions and questions. Show everything as unread."},
      {"mentions", "Mentions only",
       "Only mentions count as unread. A question to you still notifies."},
      {"muted", "Muted", @muted_hint}
    ]
  end

  defp level_name("everything"), do: "Every message"
  defp level_name("mentions"), do: "Mentions only"
  defp level_name("muted"), do: "Muted"
  defp level_name(_level), do: "Default"

  defp level_icon("everything"), do: "hero-bell-alert-mini"
  defp level_icon("mentions"), do: "hero-at-symbol-mini"
  defp level_icon("muted"), do: "hero-bell-slash-mini"
  defp level_icon(_level), do: "hero-bell-mini"

  defp room_header(assigns) do
    member_ids = MapSet.new(assigns.members, & &1.id)

    addable_agents =
      if assigns.can_post? and assigns.room.kind != "direct" do
        assigns.sidebar
        |> Map.get(:agents, [])
        |> Enum.map(&elem(&1, 0))
        |> Enum.reject(&MapSet.member?(member_ids, &1.id))
      else
        []
      end

    assigns = assign(assigns, :addable_agents, addable_agents)

    ~H"""
    <%!-- Below 640px the popovers hang from the header's right edge, not
         their button's, so a narrow phone does not push them off the left. --%>
    <header class="@container relative flex min-h-14 items-center justify-between gap-2 border-b border-line bg-base-100 px-4 @[520px]:px-6">
      <div class="flex min-w-0 flex-1 items-center gap-2">
        <Layouts.menu_button sidebar={@sidebar} threads_unread={@threads_unread} />
        <div class="flex min-w-0 flex-1 items-baseline gap-2.5">
          <h1
            id="room-title"
            class="flex min-w-0 shrink items-center gap-2 text-title font-semibold"
          >
            <span :if={@room.kind == "open"} class="shrink-0 text-ink-muted" aria-hidden="true">#</span>
            <span :if={@room.kind == "private"} class="shrink-0 text-ink-muted">
              <.icon name="hero-lock-closed-mini" class="size-4" />
              <span class="sr-only">Private room:</span>
            </span>
            <span :if={@room.kind == "direct"} class="sr-only">Direct message with</span>
            <span class="truncate">{@label}</span>
            <span :if={@room.archived_at} class="badge badge-ghost shrink-0 text-meta font-medium">
              archived
            </span>
          </h1>
          <p
            :if={@room.kind != "direct" and @room.topic}
            id="room-topic"
            title={@room.topic}
            class="hidden min-w-0 flex-1 truncate text-meta font-medium text-ink-muted sm:block"
          >
            {@room.topic}
          </p>
        </div>
      </div>

      <div class="flex shrink-0 items-center gap-1.5">
        <button
          :if={!@member? and @room.kind == "open" and is_nil(@room.archived_at)}
          type="button"
          class="btn btn-primary btn-sm"
          phx-click="join"
        >
          Join room
        </button>

        <details :if={@pins != []} id="room-pins" class="sm:relative" phx-hook="Popover">
          <summary class="btn btn-ghost btn-sm list-none text-ink-muted">
            Pinned ({length(@pins)})
          </summary>
          <ul class="absolute right-4 top-full z-20 mt-1.5 w-80 max-w-[calc(100vw-2rem)] divide-y divide-line rounded-lg border border-line bg-base-100 p-3 shadow-lg sm:right-0">
            <li
              :for={pin <- @pins}
              id={"pin-#{pin.id}"}
              class="flex items-start gap-2 py-2 first:pt-0 last:pb-0"
            >
              <.link
                navigate={~p"/rooms/#{@room.slug}?at=#{pin.id}"}
                class="min-w-0 flex-1 space-y-0.5 hover:underline"
              >
                <span class="block truncate text-body text-primary">
                  {Techat.Chat.Pins.preview(pin)}
                </span>
                <span class="block truncate text-meta font-medium text-ink-muted">
                  {TechatWeb.MemberComponents.label(pin.author)} ·
                  <time
                    datetime={Times.iso(pin.inserted_at)}
                    title={Times.full(pin.inserted_at, @zone, @clock)}
                  >
                    {Times.short(pin.inserted_at, @zone, @clock)}
                  </time>
                </span>
              </.link>
              <button
                :if={@can_pin?}
                type="button"
                class="btn btn-ghost btn-xs shrink-0"
                phx-click="unpin"
                phx-value-id={pin.id}
              >
                Unpin
              </button>
            </li>
          </ul>
        </details>
        <details :if={@member?} id="room-notifications" class="sm:relative" phx-hook="Popover">
          <summary
            class="btn btn-ghost btn-sm btn-square list-none text-ink-muted"
            aria-label={"Room notifications: #{level_name(@level)}"}
            title={"Room notifications: #{level_name(@level)}"}
          >
            <.icon name={level_icon(@level)} class="size-4" />
          </summary>
          <div class="absolute right-4 top-full z-20 mt-1.5 w-72 max-w-[calc(100vw-2rem)] rounded-lg border border-line bg-base-100 p-3 shadow-lg sm:right-0">
            <p class="mb-1 text-meta font-semibold">Room notifications</p>
            <button
              :for={{level, name, hint} <- notification_levels(@room)}
              id={"notification-level-#{level}"}
              class="flex w-full items-start gap-2 rounded-md px-2 py-1.5 text-left hover:bg-base-200"
              phx-click="notification_level"
              phx-value-level={level}
              aria-pressed={to_string(@level == level)}
            >
              <span class="min-w-0 flex-1">
                <span class="block text-body">{name}</span>
                <span class="block text-meta font-medium text-ink-muted">{hint}</span>
              </span>
              <.icon
                :if={@level == level}
                name="hero-check-mini"
                class="mt-0.5 size-4 shrink-0 text-primary"
              />
            </button>
          </div>
        </details>
        <details id="room-members" class="sm:relative" phx-hook="Popover">
          <summary
            class="btn btn-ghost btn-sm list-none gap-1.5 font-medium text-ink-muted hover:text-base-content [&::-webkit-details-marker]:hidden"
            title={"Members (#{length(@members)})"}
          >
            <.icon name="hero-users-micro" class="size-4" />
            <span class="hidden @[440px]:inline">Members ({length(@members)})</span>
            <span class="sr-only @[440px]:hidden">Members ({length(@members)})</span>
          </summary>
          <div
            role="dialog"
            aria-label="Room members"
            class="absolute right-4 top-full z-20 mt-1.5 w-80 max-w-[calc(100vw-2rem)] rounded-lg border border-line bg-base-100 p-4 shadow-lg sm:right-0"
          >
            <ul class="max-h-80 space-y-2 overflow-y-auto">
              <li
                :for={member <- @members}
                id={"room-member-#{member.id}"}
                class="flex items-center gap-2 text-body"
              >
                <.presence_avatar
                  member={member}
                  status={TechatWeb.PresenceHook.status(@presence, member.id)}
                />
                <div :if={agent?(member)} class="min-w-0">
                  <.member_name member={member} />
                  <p class="text-meta font-medium text-ink-muted">
                    agent ·
                    <.last_active at={@agents_active[member.id]} zone={@zone} clock={@clock} />
                  </p>
                </div>
                <.member_name :if={not agent?(member)} member={member} />
                <span :if={member.id == @viewer_id} class="text-meta font-medium text-ink-muted">
                  you
                </span>
              </li>
            </ul>

            <div
              :if={
                (@room.kind in ["private", "open"] and @can_post? and @addable != []) or
                  (@room.kind == "open" and is_nil(@room.archived_at) and @full_member?) or
                  (@can_post? and @room.kind != "direct" and @addable_agents != []) or
                  @members_error
              }
              class="mt-3 space-y-3 border-t border-line pt-3"
            >
              <form
                :if={@room.kind in ["private", "open"] and @can_post? and @addable != []}
                id="add-member-form"
                phx-submit="add_member"
                class="flex flex-wrap items-end gap-2"
              >
                <label class="min-w-0 flex-1">
                  <span class={field_label_class()}>
                    {if @room.kind == "open", do: "Add a guest", else: "Add people"}
                  </span>
                  <select name="member_id" class="select select-sm w-full">
                    <option :for={member <- @addable} value={member.id}>
                      {if member.role == "guest", do: "#{member.name} (guest)", else: member.name}
                    </option>
                  </select>
                </label>
                <button type="submit" class="btn btn-sm">Add</button>
              </form>

              <div
                :if={@room.kind == "open" and is_nil(@room.archived_at) and @full_member?}
                id="open-room-join-note"
                class="flex flex-wrap items-center justify-between gap-2"
              >
                <p class="text-meta font-medium text-ink-muted">
                  Anyone can join from Browse rooms.
                </p>
                <button
                  id="copy-room-link"
                  type="button"
                  class="btn btn-ghost btn-xs"
                  data-copy-link={~p"/rooms/#{@room.slug}"}
                  aria-label="Copy link"
                  title="Copy link"
                >
                  <.icon name="hero-link-micro" class="size-3.5" /> Copy link
                </button>
              </div>

              <form
                :if={@can_post? and @room.kind != "direct" and @addable_agents != []}
                id="add-agent-form"
                phx-submit="add_agent"
                class="flex flex-wrap items-end gap-2"
              >
                <label class="min-w-0 flex-1">
                  <span class={field_label_class()}>Add one of your agents</span>
                  <select name="agent_id" class="select select-sm w-full">
                    <option :for={agent <- @addable_agents} value={agent.id}>{agent.name}</option>
                  </select>
                </label>
                <button type="submit" class="btn btn-sm">Add</button>
              </form>

              <p
                :if={@members_error}
                id="members-popover-error"
                role="alert"
                class="text-meta font-medium text-error"
              >
                {@members_error}
              </p>
            </div>
          </div>
        </details>

        <details
          :if={@room.kind != "direct" and (@member? or @can_manage?)}
          id="room-settings"
          class="sm:relative"
          phx-hook="Popover"
        >
          <summary
            class="btn btn-ghost btn-sm list-none gap-1.5 font-medium text-ink-muted hover:text-base-content [&::-webkit-details-marker]:hidden"
            title="Room settings"
          >
            <.icon name="hero-cog-6-tooth-micro" class="size-4" />
            <span class="hidden @[520px]:inline">Room settings</span>
            <span class="sr-only @[520px]:hidden">Room settings</span>
          </summary>
          <div
            role="dialog"
            aria-label="Room settings"
            class="absolute right-4 top-full z-20 mt-1.5 w-80 max-w-[calc(100vw-2rem)] rounded-lg border border-line bg-base-100 p-4 shadow-lg sm:right-0"
          >
            <div class="space-y-4">
              <.form
                :if={@can_manage?}
                for={@rename_form}
                id="rename-form"
                phx-submit="rename"
                class="space-y-2"
              >
                <.input field={@rename_form[:name]} type="text" label="Room name" required />
                <.input
                  field={@rename_form[:topic]}
                  type="text"
                  label="Topic"
                  maxlength="200"
                  placeholder="Optional one-line topic"
                />
                <button type="submit" class="btn btn-sm">Save</button>
              </.form>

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
                  data-confirm={@leave_confirm}
                >
                  Leave room
                </button>
              </div>
            </div>
          </div>
        </details>
      </div>
    </header>
    """
  end

  # The floating pill: how many messages came while the list was scrolled up.
  defp jump_label(0), do: "Jump to latest"
  defp jump_label(1), do: "1 new message"
  defp jump_label(n), do: "#{n} new messages"

  attr :typing, :map, required: true

  # "Sam is typing" above the composer, in `meta`; announced politely.
  defp typing_line(assigns) do
    ~H"""
    <p
      id="typing"
      class="min-h-4 px-4 pb-1 text-meta font-medium text-ink-muted"
      aria-live="polite"
    >
      {typing_text(@typing)}
    </p>
    """
  end

  @doc false
  def typing_text(typing) do
    case typing |> Map.values() |> Enum.map(&elem(&1, 0)) |> Enum.sort() do
      [] -> ""
      [one] -> "#{one} is typing"
      [one, two] -> "#{one} and #{two} are typing"
      _ -> "Several people are typing"
    end
  end

  # Who the composer offers after "@": the room's members, not the viewer;
  # none in a big room, where the composer asks the server as you type.
  defp search_completion?(members), do: length(members) > @completion_inline_max

  defp mention_choices(members, _viewer_id) when length(members) > @completion_inline_max,
    do: []

  defp mention_choices(members, viewer_id) do
    for m <- members, m.id != viewer_id, do: completion(m)
  end

  # One choice for `@` completion: an agent carries its badge text, a
  # guest the word "guest".
  defp completion(member) do
    cond do
      TechatWeb.MemberComponents.agent?(member) ->
        %{id: member.id, name: member.name, agent: TechatWeb.MemberComponents.label(member)}

      member.role == "guest" ->
        %{id: member.id, name: member.name, guest: true}

      true ->
        %{id: member.id, name: member.name}
    end
  end

  ## Messages

  @impl true
  def handle_event(action, %{"key" => key, "project" => id}, socket)
      when action in ["link_project", "unlink_project"] and is_binary(key) do
    event = if action == "link_project", do: "link.created", else: "link.deleted"

    case Techat.Link.Rooms.edit(socket.assigns.current_scope, socket.assigns.room, key, id, event) do
      :ok ->
        {:noreply, socket}

      _ ->
        {:noreply, put_flash(socket, :error, "Could not update the link. Check the project ID.")}
    end
  end

  def handle_event("cairn_form", %{"type" => type, "id" => id}, socket),
    do: {:noreply, assign(socket, cairn: %{"type" => type, "message" => id})}

  def handle_event("close_cairn", _, socket), do: {:noreply, assign(socket, cairn: nil)}

  def handle_event("send_cairn", _params, %{assigns: %{sending_cairn?: true}} = socket) do
    {:noreply, socket}
  end

  def handle_event("send_cairn", params, %{assigns: %{cairn: form}} = socket) when is_map(form) do
    scope = socket.assigns.current_scope
    room = socket.assigns.room
    merged = Map.merge(params, form)

    {:noreply,
     socket
     |> assign(sending_cairn?: true)
     |> start_async(:send_cairn, fn -> Techat.Link.Rooms.send_item(scope, room, merged) end)}
  end

  def handle_event("notification_level", %{"level" => level}, socket) do
    case Chat.set_notification_level(socket.assigns.current_scope, socket.assigns.room, level) do
      {:ok, _} -> {:noreply, put_flash(socket, :info, "Room notifications updated.")}
      _ -> {:noreply, put_flash(socket, :error, "Could not change room notifications.")}
    end
  end

  def handle_event(event, %{"id" => id}, socket) when event in ["pin", "unpin"] do
    %{current_scope: scope, room: room} = socket.assigns
    change = if event == "pin", do: &Chat.pin_message/2, else: &Chat.unpin_message/2

    with {:ok, message} <- MessageEvents.message_here(scope, room, id),
         {:ok, _} <- change.(scope, message.id) do
      {:noreply, socket}
    else
      {:error, :pin_limit} ->
        {:noreply, put_flash(socket, :error, "Unpin one of the five messages first.")}

      {:error, :too_fast} ->
        {:noreply, put_flash(socket, :error, "Wait a moment and try again.")}

      _ ->
        {:noreply, put_flash(socket, :error, "Could not change this pin.")}
    end
  end

  def handle_event("choose_answer", %{"message" => id, "choice" => choice}, socket) do
    case Techat.Questions.choose(socket.assigns.current_scope, id, choice) do
      {:ok, _} ->
        {:noreply, socket}

      {:error, :too_fast} ->
        {:noreply, put_flash(socket, :error, "Wait a few seconds and try again.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not send that answer. Check the thread.")}
    end
  end

  def handle_event("send", params, socket) do
    %{current_scope: scope, room: room} = socket.assigns
    attrs = message_params(params)

    # "Ask to start" sends with `intent=start`: the message and its work
    # request are saved together, or neither is.
    post =
      if params["intent"] == "start",
        do: &Techat.Work.post_and_ask(scope, room, attrs, &1),
        else: &Chat.create_message(scope, room, attrs, &1)

    case MessageFiles.send(socket, :files, post) do
      {:ok, _message} when not socket.assigns.following? ->
        # This page stops short of the newest message, so the one just sent is
        # not on it: open the room at its latest, the composer's draft gone.
        {:noreply,
         socket
         |> push_event("composer:sent", %{})
         |> push_navigate(to: ~p"/rooms/#{room.slug}")}

      {:ok, message} ->
        # The message itself arrives through the room's topic, like everyone else's.
        {:noreply,
         socket
         |> assign(composer: to_form(Chat.change_message(), as: :message), composer_error: nil)
         |> assign(typing_sent_at: nil)
         |> mentions_capped(message)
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

  ## Work requests

  # "Ask to start" on a message opens the chooser of agents above the composer.
  def handle_event("choose_agent", %{"id" => id}, socket) do
    case message_shown(socket, id) do
      {:ok, message, place} when socket.assigns.startable_agents != [] ->
        {:noreply, assign(socket, chooser: %{message: message, place: place, error: nil})}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("close_chooser", _params, socket), do: {:noreply, assign(socket, chooser: nil)}

  def handle_event("ask_to_start", %{"message_id" => id, "agent_id" => agent_id}, socket) do
    scope = socket.assigns.current_scope

    with {:ok, message, _place} <- message_shown(socket, id),
         {:ok, request} <- Techat.Work.ask_to_start(scope, message.id, agent_id) do
      {:noreply,
       socket
       |> assign(chooser: nil)
       |> put_flash(:info, "Asked #{TechatWeb.MemberComponents.label(request.agent)} to start.")}
    else
      {:error, reason} ->
        message = WorkComponents.refusal(reason)

        case socket.assigns.chooser do
          %{} = chooser -> {:noreply, assign(socket, chooser: %{chooser | error: message})}
          nil -> {:noreply, put_flash(socket, :error, message)}
        end
    end
  end

  def handle_event("cancel_work", %{"id" => id}, socket) do
    case Techat.Work.cancel(socket.assigns.current_scope, id) do
      {:ok, _request} ->
        {:noreply, put_flash(socket, :info, "Work request cancelled.")}

      {:error, :closed} ->
        {:noreply, put_flash(socket, :error, "That work request already ended.")}

      {:error, _} ->
        {:noreply, socket}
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
         |> stream(:messages, entries |> with_new_line(socket) |> Enum.reverse(), at: 0)
         |> stream_insert(:messages, with_new_line(boundary, socket))
         |> assign(oldest: hd(messages), more?: more?)}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  def handle_event("load_older", _params, socket), do: {:noreply, socket}

  ## Files

  def handle_event("validate_upload", _params, socket), do: {:noreply, socket}

  def handle_event("cancel_upload", params, socket) do
    {:noreply,
     socket |> MessageFiles.cancel(:files, params["ref"]) |> assign(composer_error: nil)}
  end

  # Reading older messages (opened from a search result): the page after the
  # newest one on screen. When it reaches the end, new messages follow again.
  def handle_event(
        "load_newer",
        _params,
        %{assigns: %{following?: false, newest: newest}} = socket
      )
      when not is_nil(newest) do
    %{current_scope: scope, room: room, zone: zone} = socket.assigns

    case Chat.list_messages_after(scope, room, newest.id) do
      {:ok, [], _} ->
        {:noreply, assign(socket, following?: true)}

      {:ok, messages, more?} ->
        {:noreply,
         socket
         |> stream(
           :messages,
           MessageEntries.build(messages, newest, zone) |> with_new_line(socket)
         )
         |> assign(newest: List.last(messages), following?: not more?)}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  def handle_event("load_newer", _params, socket), do: {:noreply, socket}

  def handle_event("edit", %{"id" => id}, socket) do
    with {:ok, message} <- own_message_here(socket, id) do
      {:noreply, socket |> editing(message.id, true, message) |> put_entry(message)}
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
        {:ok, message} ->
          {:noreply, socket |> editing(message.id, false) |> mentions_capped(message)}

        {:error, %Ecto.Changeset{} = changeset} ->
          form = to_form(Map.put(changeset, :action, :update), as: :message)
          {:noreply, socket |> editing(message.id, form) |> put_entry(message)}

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

  # A reaction on a message in the room's list. The thread panel handles
  # `thread_react` for the open thread.
  def handle_event("react", %{"id" => id, "key" => key}, socket) when is_binary(key) do
    %{current_scope: scope, room: room} = socket.assigns

    with {:ok, message} <- MessageEvents.message_here(scope, room, id),
         {:ok, _change, _message} <- Chat.toggle_reaction(scope, message.id, key) do
      {:noreply, socket}
    else
      {:error, reason} when reason in [:too_fast, :archived, :not_joined] ->
        {:noreply, put_flash(socket, :error, ReactionComponents.refusal(reason))}

      _ ->
        {:noreply, socket}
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
    socket = flush_read(socket)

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
    old = socket.assigns.room

    case Chat.rename_room(socket.assigns.current_scope, old.id, attrs) do
      {:ok, room} ->
        {:noreply, socket |> assign_room(room) |> put_flash(:info, rename_flash(old, room))}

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
         |> assign(members_error: nil)
         |> assign_room(socket.assigns.room)
         |> put_flash(:info, "#{member.name} was added to the room.")}

      {:error, reason} ->
        {:noreply, assign(socket, members_error: refusal(reason))}
    end
  end

  def handle_event("add_agent", %{"agent_id" => agent_id}, socket) do
    %{current_scope: scope, room: room} = socket.assigns

    case Techat.Accounts.Agents.add_to_room(scope, agent_id, room.id) do
      {:ok, _room} ->
        {:noreply,
         socket
         |> assign(members_error: nil)
         |> assign_room(room)
         |> put_flash(:info, "Agent added to the room.")}

      {:error, :archived} ->
        {:noreply, assign(socket, members_error: refusal(:archived))}

      {:error, :not_joined} ->
        {:noreply, assign(socket, members_error: refusal(:not_joined))}

      {:error, _} ->
        {:noreply, assign(socket, members_error: "That agent cannot be added to this room.")}
    end
  end

  ## Getting started

  def handle_event(
        "getting_started_toggle",
        _params,
        %{assigns: %{getting_started: %{}}} = socket
      ),
      do: {:noreply, update(socket, :getting_started, &%{&1 | open?: !&1.open?})}

  def handle_event(
        "getting_started_dismiss",
        _params,
        %{assigns: %{getting_started: %{}}} = socket
      ) do
    GettingStarted.finish(socket.assigns.current_scope)
    {:noreply, assign(socket, getting_started: nil)}
  end

  # Only the browser knows it is running installed (`display-mode: standalone`).
  def handle_event(
        "getting_started_installed",
        _params,
        %{assigns: %{getting_started: %{}}} = socket
      ),
      do: {:noreply, refresh_getting_started(socket, %{installed?: true})}

  # Only the page knows it runs in the desktop app (the DesktopApp hook).
  def handle_event(
        "desktop_app",
        _params,
        %{assigns: %{getting_started: %{}}} = socket
      ),
      do: {:noreply, refresh_getting_started(socket, %{desktop_app?: true})}

  ## Read state and typing

  def handle_event("window_focus", %{"focused" => true}, socket) do
    {:noreply, socket |> assign(focused?: true) |> mark_read() |> report_viewing()}
  end

  # Losing focus writes how far the member read, then stops reading.
  def handle_event("window_focus", %{"focused" => false}, socket) do
    {:noreply,
     socket |> flush_read() |> assign(focused?: false) |> mark_read() |> report_viewing()}
  end

  # A page opened at an older message has been scrolled to the room's end.
  def handle_event("caught_up", _params, %{assigns: %{following?: true}} = socket) do
    {:noreply, socket |> assign(caught_up?: true, at_bottom?: true) |> mark_read()}
  end

  def handle_event("caught_up", _params, socket), do: {:noreply, socket}

  # The list reached its bottom, or left it. Away from it, what arrives
  # stays unread: what the page read so far is written first, so the
  # sidebar counts from there.
  def handle_event("at_bottom", %{"at_bottom" => true}, socket) do
    {:noreply, socket |> assign(at_bottom?: true) |> mark_read()}
  end

  def handle_event("at_bottom", %{"at_bottom" => false}, socket) do
    {:noreply, socket |> flush_read() |> assign(at_bottom?: false) |> mark_read()}
  end

  # `@` completion in a big room: members whose name starts with the text.
  def handle_event("mention_search", %{"q" => q}, socket) when is_binary(q) do
    %{current_scope: scope, room: room} = socket.assigns

    members =
      case Techat.Chat.ActionLimiter.hit(:search, scope.member.id) do
        :ok -> for m <- Chat.search_room_members(scope, room, q), do: completion(m)
        {:error, _} -> []
      end

    {:reply, %{members: members}, socket}
  end

  # Tells the room at most once every two seconds, whatever the page sends.
  def handle_event("typing", _params, socket) do
    now = System.monotonic_time(:millisecond)
    last = socket.assigns.typing_sent_at

    if is_nil(last) or now - last >= @typing_every_ms do
      Chat.typing(socket.assigns.current_scope, socket.assigns.room)
      {:noreply, assign(socket, typing_sent_at: now)}
    else
      {:noreply, socket}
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

  defp rename_flash(old, room) do
    name_changed? = room.name != old.name
    topic_changed? = room.topic != old.topic

    cond do
      name_changed? and topic_changed? -> "Room name and topic saved."
      name_changed? -> "Room renamed."
      topic_changed? and is_nil(room.topic) -> "Topic removed."
      topic_changed? -> "Topic saved."
      true -> "Room settings saved."
    end
  end

  ## Live updates

  @impl true
  def handle_info(:links_changed, socket) do
    links = Techat.Link.Rooms.state(socket.assigns.room)
    send(self(), :refresh_links)
    replace_links(socket, links)
  end

  def handle_info(:links_refreshed, socket) do
    replace_links(socket, Techat.Link.Rooms.state(socket.assigns.room))
  end

  def handle_info(:refresh_links, socket) do
    room = socket.assigns.room

    if socket.assigns.links.projects != [] and socket.assigns.links.active != [] do
      Techat.Link.Worker.request_refresh(room)
    end

    {:noreply, socket}
  end

  def handle_info(:flush_read, socket), do: {:noreply, flush_read(socket)}

  def handle_info(:getting_started_changed, socket),
    do: {:noreply, refresh_getting_started(socket, %{})}

  def handle_info({:message_created, message}, socket) do
    %{newest: newest, zone: zone} = socket.assigns

    if (newest != nil and message.id <= newest.id) or not socket.assigns.following? do
      {:noreply, socket}
    else
      entry = MessageEntries.entry(message, newest, zone)

      {:noreply,
       socket
       |> stream_insert(:messages, with_new_line(entry, socket))
       |> assign(newest: message, oldest: socket.assigns.oldest || message)
       |> assign(typing: Map.delete(socket.assigns.typing, message.author_id))
       |> agent_posted(message)
       |> count_arrival(message)
       |> mark_read()}
    end
  end

  def handle_info({:pins_changed, id}, socket) do
    %{current_scope: scope, room: room} = socket.assigns
    socket = assign(socket, pins: Chat.list_pins(scope, room))

    with {:ok, message} <- MessageEvents.message_here(scope, room, id),
         true <- loaded?(socket, message) do
      {:noreply, put_entry(socket, message)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_info({event, message}, socket)
      when event in [:message_updated, :message_deleted] do
    socket =
      if Enum.any?(socket.assigns.pins, &(&1.id == message.id)),
        do:
          assign(socket, pins: Chat.list_pins(socket.assigns.current_scope, socket.assigns.room)),
        else: socket

    if loaded?(socket, message),
      do: {:noreply, put_entry(socket, message)},
      else: {:noreply, socket}
  end

  # A parent's reply count or latest replier changed. A message being edited
  # keeps its form through every redraw (`with_new_line/2`).
  def handle_info({:thread_changed, parent}, socket) do
    if loaded?(socket, parent),
      do: {:noreply, put_entry(socket, parent)},
      else: {:noreply, socket}
  end

  # Someone reacted; a thread-only reply is the thread panel's.
  def handle_info({:reactions_changed, message}, socket) do
    if (is_nil(message.parent_id) or message.also_in_room) and loaded?(socket, message),
      do: {:noreply, put_entry(socket, message)},
      else: {:noreply, socket}
  end

  def handle_info({:room_updated, room}, socket), do: {:noreply, recheck(socket, room)}

  # The member's own other windows are not "someone typing".
  def handle_info({:typing, member_id, _name}, socket)
      when member_id == socket.assigns.current_scope.member.id,
      do: {:noreply, socket}

  def handle_info({:typing, member_id, name}, socket) do
    Process.send_after(self(), :typing_expire, @typing_ms + 100)
    until = System.monotonic_time(:millisecond) + @typing_ms
    {:noreply, assign(socket, typing: Map.put(socket.assigns.typing, member_id, {name, until}))}
  end

  def handle_info(:typing_expire, socket) do
    now = System.monotonic_time(:millisecond)

    typing =
      for {id, {_name, until} = v} <- socket.assigns.typing, until > now, into: %{}, do: {id, v}

    {:noreply, assign(socket, typing: typing)}
  end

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

  # What Leave room asks. A member can rejoin an open room from Browse
  # rooms; a guest cannot rejoin any room, so for a guest every room reads
  # as a private one does, and leaving their last room leaves them none.
  defp leave_confirm(room, scope, sidebar_rooms) do
    guest? = Techat.Accounts.Member.guest?(scope.member)
    last? = Enum.all?(sidebar_rooms, &(&1.id == room.id))

    cond do
      guest? and last? ->
        "Leave this room? Someone in it or an owner will have to add you back. " <>
          "It is your last room: you will see no rooms until someone adds you to one."

      guest? ->
        "Leave this room? Someone in it or an owner will have to add you back."

      room.kind == "private" ->
        "Leave this private room? Someone in it will have to add you back."

      true ->
        "Leave this room?"
    end
  end

  # A message an "Ask to start" event names: one in the room's list, or a
  # reply in the open thread, through the helper every message event uses.
  defp message_shown(socket, id) do
    %{current_scope: scope, room: room} = socket.assigns

    case MessageEvents.message_here(scope, room, id) do
      {:ok, message} ->
        {:ok, message, :room}

      _ ->
        with %{parent: %{id: parent_id}} <- socket.assigns[:thread],
             {:ok, message} <-
               MessageEvents.message_here(scope, room, id, {:thread, parent_id}) do
          {:ok, message, :thread}
        else
          _ -> {:error, :not_found}
        end
    end
  end

  # A message by someone else that came while the list was scrolled up: the
  # "Jump to latest" pill counts it until the bottom is reached again.
  defp count_arrival(%{assigns: %{at_bottom?: false}} = socket, message) do
    if message.author_id == socket.assigns.current_scope.member.id,
      do: socket,
      else: update(socket, :arrived, &(&1 + 1))
  end

  defp count_arrival(socket, _message), do: socket

  # An agent that just posted is active now.
  defp agent_posted(socket, %{author: author}) do
    if agent?(author), do: assign_agents_active(socket), else: socket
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
    stream_insert(socket, :messages, with_new_line(entry, socket))
  end

  # The messages with their edit form open, each with its form, so any
  # redraw of the message keeps the form (`with_new_line/2`).
  defp editing(socket, id, true, message),
    do: editing(socket, id, to_form(%{"body" => message.body}, as: :message))

  defp editing(socket, id, false), do: update(socket, :editing, &Map.delete(&1, id))
  defp editing(socket, id, form), do: update(socket, :editing, &Map.put(&1, id, form))

  defp loaded?(%{assigns: %{oldest: %{id: oldest_id}, newest: %{id: newest_id}}}, message),
    do: message.id >= oldest_id and message.id <= newest_id

  defp loaded?(_socket, _message), do: false

  defp message_params(params),
    do: %{"body" => Map.get(FormParams.fields(params, "message"), "body", "")}

  defp mentions_capped(socket, %{mentions_capped: true}) do
    put_flash(
      socket,
      :info,
      "Only the first #{Chat.max_mentions()} mentions in a message count. The rest are plain text."
    )
  end

  defp mentions_capped(socket, _message), do: socket

  defp first_error(changeset) do
    case changeset.errors do
      [{_field, error} | _] -> TechatWeb.CoreComponents.translate_error(error)
      [] -> "The message was not sent. Try again."
    end
  end

  defp refusal(reason) do
    cond do
      MessageFiles.refusal?(reason) -> UploadComponents.refusal(reason)
      work_refusal?(reason) -> WorkComponents.refusal(reason)
      true -> plain_refusal(reason)
    end
  end

  defp work_refusal?({:not_allowed, _agent}), do: true
  defp work_refusal?(reason), do: reason in [:one_agent, :agent_not_in_room, :already_asked]

  defp plain_refusal(:last_member),
    do: "You are the last member. Archive the room instead of leaving it."

  defp plain_refusal(:too_fast),
    do: "You are posting too fast. Wait a few seconds and send again."

  defp plain_refusal(:archived), do: "This room is archived, so it is read-only."
  defp plain_refusal(:not_joined), do: "Join this room to post in it."
  defp plain_refusal(:not_allowed), do: "Only the room's creator or the owner can do that."
  defp plain_refusal(:no_member), do: "That member cannot be added. Choose someone from the list."
  defp plain_refusal(:direct), do: "A direct message keeps the same people, so nobody leaves it."

  defp plain_refusal(_),
    do: "That is not there any more. Reload the page to see the room as it is now."

  @impl true
  def handle_async(:send_cairn, {:ok, :ok}, socket) do
    {:noreply,
     socket
     |> assign(sending_cairn?: false, cairn: nil)
     |> put_flash(:info, "Sent to Cairn.")}
  end

  def handle_async(:send_cairn, {:ok, {:error, :conflict}}, socket) do
    {:noreply,
     socket
     |> assign(sending_cairn?: false)
     |> put_flash(
       :error,
       "That was already sent with different details, or is still being sent. Change the title or wait a moment and try again."
     )}
  end

  def handle_async(:send_cairn, _other, socket) do
    {:noreply,
     socket
     |> assign(sending_cairn?: false)
     |> put_flash(:error, "Could not send. Check the title and project, then try again.")}
  end

  defp replace_links(socket, links) do
    toggled? = Enum.empty?(socket.assigns.links.items) != Enum.empty?(links.items)
    socket = assign(socket, links: links)
    socket = if toggled?, do: refresh_loaded_messages(socket), else: socket
    {:noreply, socket}
  end

  defp refresh_loaded_messages(%{assigns: %{oldest: nil}} = socket), do: socket
  defp refresh_loaded_messages(%{assigns: %{newest: nil}} = socket), do: socket

  defp refresh_loaded_messages(socket) do
    %{
      current_scope: scope,
      room: room,
      oldest: oldest,
      newest: newest,
      zone: zone
    } = socket.assigns

    messages = loaded_messages_in_range(scope, room, oldest.id, newest.id)
    previous = Chat.previous_message(scope, oldest)
    entries = MessageEntries.build(messages, previous, zone)

    # A message being edited keeps its form (`with_new_line/2`).
    Enum.reduce(entries, socket, &stream_insert(&2, :messages, with_new_line(&1, &2)))
  end

  defp loaded_messages_in_range(scope, room, oldest_id, newest_id) do
    first =
      case Chat.list_messages(scope, room, before: oldest_id + 1, limit: 1) do
        {:ok, [%{id: ^oldest_id} = m], _} -> [m]
        _ -> []
      end

    if oldest_id < newest_id,
      do: do_loaded_messages_in_range(scope, room, oldest_id, newest_id, first),
      else: first
  end

  defp do_loaded_messages_in_range(scope, room, after_id, newest_id, acc) do
    case Chat.list_messages_after(scope, room, after_id) do
      {:ok, [], _} ->
        acc

      {:ok, batch, more?} ->
        in_range = Enum.take_while(batch, &(&1.id <= newest_id))
        acc = acc ++ in_range
        last = List.last(in_range)

        if more? and last != nil and last.id < newest_id,
          do: do_loaded_messages_in_range(scope, room, last.id, newest_id, acc),
          else: acc

      {:error, _} ->
        acc
    end
  end

  attr :iso, :string, default: nil
  attr :zone, :string, required: true
  attr :clock, :atom, default: :h24

  defp link_time(assigns) do
    assigns = assign(assigns, :dt, Times.parse_iso(assigns.iso))

    ~H"""
    <time
      :if={@dt}
      datetime={Times.iso(@dt)}
      title={Times.full(@dt, @zone, @clock)}
      class="tabular-nums"
    >
      {Times.short(@dt, @zone, @clock)}
    </time>
    """
  end
end
