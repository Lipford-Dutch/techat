defmodule TechatWeb.SearchLive do
  @moduledoc """
  The search page, `/search`: one box, a room and a member to limit it to,
  and the results as message groups, newest first, 20 a page. What is
  searched for lives in the address (`?q=`, `room`, `from`, `page`), so a
  search can be shared, reloaded and paged. The rules are in `Techat.Search`;
  this module keeps the page and calls it.
  """
  use TechatWeb, :live_view

  alias Techat.{Chat, Search}
  alias TechatWeb.{FormParams, MessageEntries, SearchHighlight, Times}

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope
    zone = if connected?(socket), do: Times.zone(get_connect_params(socket)["time_zone"])

    {:ok,
     assign(socket,
       page_title: "Search",
       zone: zone || "Etc/UTC",
       authors: Search.list_authors(scope),
       former_authors: Search.list_former_authors(scope)
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    query = FormParams.text(params, "q")
    room_slug = FormParams.text(params, "room")
    author = FormParams.text(params, "from")
    page = FormParams.page(params)

    socket
    |> assign(query: query, room: room_slug, from: author, page: page)
    |> assign_room_options(room_slug)
    |> run_search()
    |> then(&{:noreply, &1})
  end

  # The rooms to choose from: the member's own, plus the one in the address
  # when it is another they may read.
  defp assign_room_options(socket, slug) do
    scope = socket.assigns.current_scope

    {chosen, extra} =
      case slug != "" && Chat.get_room(scope, slug) do
        {:ok, room} -> {room, [room]}
        _ -> {nil, []}
      end

    # Direct messages are the member's own (the sidebar lists only those), so
    # nobody is offered a conversation they are not in.
    options =
      Enum.uniq_by(
        socket.assigns.sidebar_rooms ++ socket.assigns.sidebar.direct ++ extra,
        & &1.id
      )

    assign(socket,
      room_options: Enum.map(options, &{&1, room_label(socket.assigns.current_scope, &1)}),
      chosen_room: chosen
    )
  end

  defp run_search(%{assigns: %{query: ""}} = socket), do: assign(socket, outcome: :idle)

  defp run_search(socket) do
    %{current_scope: scope, query: query, room: slug, from: from, page: page} = socket.assigns

    opts = [
      page: page,
      # A room that is not there or not readable matches nothing.
      room: if(slug == "", do: nil, else: socket.assigns.chosen_room || :none),
      author: if(from == "", do: nil, else: from)
    ]

    case Search.search(scope, query, opts) do
      {:ok, found} -> assign(socket, outcome: {:ok, present(found, socket.assigns.zone, scope)})
      {:error, reason} -> assign(socket, outcome: {:error, reason})
    end
  end

  # Each result as the entry the message group draws: always the head of its
  # own group, with no day separator, because it carries its own date.
  defp present(found, zone, scope) do
    # One label per room, not per result.
    labels =
      found.results
      |> Enum.map(& &1.room)
      |> Enum.uniq_by(& &1.id)
      |> Map.new(&{&1.id, room_label(scope, &1)})

    results =
      for message <- found.results do
        entry = message |> MessageEntries.entry(nil, zone) |> Map.put(:day, nil)

        %{
          entry: entry,
          message: message,
          room: message.room,
          # What a person reads as the room's name; a direct message has none
          # of its own, `Chat.room_label/2` names the other members.
          room_label: Map.fetch!(labels, message.room_id),
          mentions: for(mn <- message.mentions, do: {mn.member_id, mn.member.name})
        }
      end

    %{found | results: results}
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
      current_page={:search}
    >
      <h1 class="text-title font-semibold">Search messages</h1>

      <form
        id="search-form"
        role="search"
        action={~p"/search"}
        method="get"
        phx-submit="search"
        class="space-y-3"
      >
        <div class="flex gap-2">
          <label for="search-q" class="sr-only">Words to search for</label>
          <input
            id="search-q"
            type="search"
            name="q"
            value={@query}
            phx-mounted={@query == "" && JS.focus()}
            maxlength={Search.max_chars()}
            autocomplete="off"
            placeholder="Search messages"
            class="input h-9 min-h-9 min-w-0 flex-1 border-line-strong bg-base-100 text-body placeholder:text-ink-muted placeholder:opacity-100"
          />
          <button type="submit" class="btn btn-primary h-9 min-h-9">Search</button>
        </div>
        <div class="flex flex-wrap gap-3">
          <label class="min-w-0 flex-1 basis-40">
            <span class="label mb-1 text-meta font-medium">In this room</span>
            <select id="search-room" name="room" class="select h-9 min-h-9 w-full border-line-strong">
              <option value="">All rooms</option>
              <option
                :for={{room, label} <- @room_options}
                value={room.slug}
                selected={room.slug == @room}
              >
                {label}
              </option>
            </select>
          </label>
          <label class="min-w-0 flex-1 basis-40">
            <span class="label mb-1 text-meta font-medium">From</span>
            <select id="search-from" name="from" class="select h-9 min-h-9 w-full border-line-strong">
              <option value="">Anyone</option>
              <option
                :for={member <- @authors}
                value={member.id}
                selected={to_string(member.id) == @from}
              >
                {TechatWeb.MemberComponents.label(member)}
              </option>
              <optgroup :if={@former_authors != []} label="Former members">
                <option
                  :for={member <- @former_authors}
                  value={member.id}
                  selected={to_string(member.id) == @from}
                >
                  {TechatWeb.MemberComponents.label(member)}
                </option>
              </optgroup>
            </select>
          </label>
        </div>
      </form>

      <section id="search-results" aria-label="Results" class="space-y-3">
        <%= case @outcome do %>
          <% :idle -> %>
            <p id="search-hint" class="text-body text-ink-muted">
              Type the words to look for. Put quotes around a phrase, like "launch plan".
            </p>
          <% {:error, reason} -> %>
            <p id="search-error" role="alert" class="text-body text-ink-muted">
              {error_text(reason)}
            </p>
          <% {:ok, %{results: []}} -> %>
            <p id="search-empty" class="text-body text-ink-muted">
              No messages match "{@query}" here. Check the spelling, or try fewer words.
            </p>
          <% {:ok, found} -> %>
            <ol id="results" aria-label="Messages found">
              <.message_group
                :for={result <- found.results}
                id={"result-#{result.message.id}"}
                entry={result.entry}
                zone={@zone}
              >
                <p
                  class="truncate text-meta font-medium text-ink-muted"
                  title={result.room_label}
                >
                  in {result.room_label}<span :if={result.message.parent_id}> · replied to a thread</span>
                </p>
                <p class="message-body whitespace-pre-wrap break-words text-body">
                  {SearchHighlight.excerpt(result.message.body, found.words, result.mentions)}
                </p>
                <.link
                  navigate={result_path(result)}
                  class="mt-1 inline-flex text-code font-semibold text-primary hover:underline"
                >
                  {if result.message.parent_id, do: "Open in thread", else: "Open in room"}<span class="sr-only">, {result.room_label}</span>
                </.link>
              </.message_group>
            </ol>
            <nav
              :if={found.page > 1 or found.more?}
              aria-label="More results"
              class="flex flex-wrap items-center gap-2"
            >
              <.link
                :if={found.page > 1}
                id="newer-results"
                patch={page_path(assigns, found.page - 1)}
                class="btn btn-sm"
              >
                Newer results
              </.link>
              <.link
                :if={found.more?}
                id="older-results"
                patch={page_path(assigns, found.page + 1)}
                class="btn btn-sm"
              >
                Older results
              </.link>
              <span class="text-meta font-medium text-ink-muted">Page {found.page}</span>
            </nav>
        <% end %>
      </section>
    </Layouts.app>
    """
  end

  ## Events

  @impl true
  def handle_event("search", params, socket) when is_map(params) do
    {:noreply, push_patch(socket, to: search_path(FormParams.text(params, "q"), params, 1))}
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  ## Addresses

  defp page_path(assigns, page),
    do: search_path(assigns.query, %{"room" => assigns.room, "from" => assigns.from}, page)

  # `/search` with only the parts that are set.
  defp search_path(query, params, page) do
    parts =
      [q: query, room: FormParams.text(params, "room"), from: FormParams.text(params, "from")]
      |> Enum.reject(fn {_key, value} -> value == "" end)
      |> Kernel.++(if page > 1, do: [page: page], else: [])

    ~p"/search?#{parts}"
  end

  # A reply opens its thread at the reply; any other message opens its room
  # at the message.
  defp result_path(%{message: %{parent_id: nil} = message, room: room}),
    do: ~p"/rooms/#{room.slug}?#{[at: message.id]}"

  defp result_path(%{message: message, room: room}),
    do: ~p"/rooms/#{room.slug}/threads/#{message.parent_id}?#{[at: message.id]}"

  ## Words

  defp error_text(:blank), do: "Type a word or a phrase to search for."

  defp error_text(:too_long),
    do: "That search is too long. Use up to #{Search.max_chars()} characters and 12 words."

  defp error_text(:too_fast), do: "You are searching too fast. Wait a few seconds and try again."
  defp error_text(_), do: "Search is not available right now. Reload the page and try again."

  defp room_label(scope, %{kind: "direct"} = room) do
    case Chat.room_label(scope, room) do
      {:ok, label} -> label
      _ -> "Direct message"
    end
  end

  defp room_label(_scope, %{name: name, kind: "private"}), do: "#{name} (private)"
  defp room_label(_scope, %{name: name}), do: "# #{name}"
end
