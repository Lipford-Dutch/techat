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
  alias Techat.Search.{PlainText, Query}
  alias TechatWeb.{FormParams, MessageEntries, SearchHighlight, Times}

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {zone, clock} =
      if connected?(socket),
        do: Times.from_connect_params(get_connect_params(socket)),
        else: Times.from_connect_params(nil)

    {:ok,
     assign(socket,
       page_title: "Search",
       zone: zone,
       clock: clock,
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

    {in_room, missing_room, from_member} =
      resolve_inline_filters(socket.assigns.current_scope, query, socket.assigns)

    selected_room =
      cond do
        room_slug != "" -> room_slug
        in_room -> in_room.slug
        true -> ""
      end

    selected_from =
      cond do
        author != "" -> author
        from_member -> to_string(from_member.id)
        true -> ""
      end

    socket
    |> assign(
      query: query,
      room: room_slug,
      from: author,
      selected_room: selected_room,
      selected_from: selected_from,
      missing_room: missing_room,
      page: page
    )
    |> assign_room_options(room_slug, in_room)
    |> run_search()
    |> then(&{:noreply, &1})
  end

  # The rooms to choose from: the member's own, plus the one in the address
  # or `in:` filter when it is another they may read.
  defp assign_room_options(socket, slug, in_room) do
    scope = socket.assigns.current_scope

    {chosen, extra} =
      case slug != "" && Chat.get_room(scope, slug) do
        {:ok, room} -> {room, [room]}
        _ -> {nil, []}
      end

    extra = if in_room, do: [in_room | extra], else: extra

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

  defp resolve_inline_filters(_scope, "", _assigns), do: {nil, nil, nil}

  defp resolve_inline_filters(scope, query, assigns) do
    case Query.parse(query) do
      {:ok, %{filters: filters}} ->
        in_tokens = Enum.filter(filters, &String.starts_with?(&1, "in:"))
        {in_room, missing_room} = resolve_in_tokens(scope, in_tokens)

        from_member =
          filters
          |> Enum.find(&String.starts_with?(&1, "from:"))
          |> resolve_from_token(assigns.authors ++ assigns.former_authors)

        {in_room, missing_room, from_member}

      _ ->
        {nil, nil, nil}
    end
  end

  defp resolve_in_tokens(_scope, []), do: {nil, nil}

  defp resolve_in_tokens(scope, tokens) do
    resolved =
      Enum.map(tokens, fn token ->
        target = Query.room_filter(token)
        {target, Search.resolve_room(scope, target)}
      end)

    case Enum.find(resolved, fn {_target, room} -> is_nil(room) end) do
      {missing, nil} -> {nil, missing}
      nil -> {resolved |> List.first() |> elem(1), nil}
    end
  end

  defp resolve_from_token(nil, _members), do: nil

  defp resolve_from_token(token, members) do
    target = token |> Query.from_filter() |> String.downcase()
    Enum.find(members, &(String.downcase(&1.name) == target))
  end

  defp run_search(%{assigns: %{query: "", room: "", from: ""}} = socket),
    do: assign(socket, outcome: :idle)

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
      update_ready={@update_ready?}
      current_page={:search}
    >
      <:header>
        <h1 class="text-title font-semibold">Search messages</h1>
      </:header>

      <form
        id="search-form"
        role="search"
        action={~p"/search"}
        method="get"
        phx-submit="search"
        phx-change="filter"
        class="space-y-3"
      >
        <div class="flex gap-2">
          <label for="search-q" class="sr-only">Words to search for</label>
          <input
            id="search-q"
            type="search"
            name="q"
            value={@query}
            phx-mounted={@outcome == :idle && JS.focus()}
            maxlength={Search.max_chars()}
            autocomplete="off"
            placeholder="Search messages"
            class="input h-9 min-h-9 min-w-0 flex-1 border-line-strong bg-base-100 text-body placeholder:text-ink-muted placeholder:opacity-100"
          />
          <button type="submit" class="btn btn-primary h-9 min-h-9">Search</button>
        </div>
        <div class="flex flex-wrap gap-3">
          <label class="min-w-0 flex-1 basis-40">
            <span class="label mb-1 text-meta font-medium">Room</span>
            <select id="search-room" name="room" class="select h-9 min-h-9 w-full border-line-strong">
              <option value="">All rooms</option>
              <option
                :for={{room, label} <- @room_options}
                value={room.slug}
                selected={room.slug == @selected_room}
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
                selected={to_string(member.id) == @selected_from}
              >
                {TechatWeb.MemberComponents.label(member)}
              </option>
              <optgroup :if={@former_authors != []} label="Former members">
                <option
                  :for={member <- @former_authors}
                  value={member.id}
                  selected={to_string(member.id) == @selected_from}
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
              Filter with from:"Rae Lee", in:general or has:file.
            </p>
          <% {:error, reason} -> %>
            <p id="search-error" role="alert" class="text-body text-ink-muted">
              {error_text(reason)}
            </p>
          <% {:ok, %{results: []}} -> %>
            <p id="search-empty" class="text-body text-ink-muted">
              {empty_text(@query, @missing_room)}
            </p>
          <% {:ok, found} -> %>
            <p id="search-count" class="text-meta font-medium text-ink-muted tabular-nums">
              {result_count(found.total)}
            </p>
            <ol id="results" aria-label="Messages found">
              <.message_group
                :for={result <- found.results}
                id={"result-#{result.message.id}"}
                entry={result.entry}
                zone={@zone}
                clock={@clock}
                show_date
              >
                <p
                  class="truncate text-meta font-medium text-ink-muted"
                  title={result.room_label}
                >
                  in {result.room_label}<span :if={result.message.parent_id}> · replied to a thread</span>
                </p>
                <p class="message-body break-words text-body">
                  {result_excerpt(result, found.words)}
                </p>
                <.link
                  navigate={result_path(result)}
                  class="mt-1 inline-flex text-code font-semibold text-primary hover:underline pointer-coarse:py-1"
                >
                  {if result.message.parent_id, do: "Open in thread", else: "Open in room"}<span class="sr-only">, {result.room_label}</span>
                </.link>
              </.message_group>
            </ol>
            <.pagination
              prev_patch={if found.page > 1, do: page_path(assigns, found.page - 1)}
              next_patch={if found.more?, do: page_path(assigns, found.page + 1)}
              prev_id="newer-results"
              next_id="older-results"
              prev_label="Newer results"
              next_label="Older results"
              page={found.page}
              aria_label="More results"
            />
        <% end %>
      </section>
    </Layouts.app>
    """
  end

  ## Events

  @impl true
  def handle_event("search", params, socket) when is_map(params) do
    q = FormParams.text(params, "q")
    {has_in?, has_from?} = inline_filter_presence(q)

    params =
      params
      |> then(&if(has_in?, do: Map.put(&1, "room", ""), else: &1))
      |> then(&if(has_from?, do: Map.put(&1, "from", ""), else: &1))

    {:noreply, push_patch(socket, to: search_path(q, params, 1))}
  end

  def handle_event("filter", %{"_target" => ["q"]}, socket), do: {:noreply, socket}

  def handle_event("filter", params, socket) when is_map(params) do
    target = params["_target"]
    q = FormParams.text(params, "q")
    room = FormParams.text(params, "room")
    from = FormParams.text(params, "from")

    room_changed? =
      target == ["room"] or (is_nil(target) and room != socket.assigns.selected_room)

    from_changed? =
      target == ["from"] or (is_nil(target) and from != socket.assigns.selected_from)

    if room_changed? or from_changed? do
      q =
        q
        |> then(&if(room_changed?, do: Query.strip_filter(&1, "in"), else: &1))
        |> then(&if(from_changed?, do: Query.strip_filter(&1, "from"), else: &1))

      {has_in?, has_from?} = inline_filter_presence(q)

      params =
        params
        |> then(&if(has_in?, do: Map.put(&1, "room", ""), else: &1))
        |> then(&if(has_from?, do: Map.put(&1, "from", ""), else: &1))

      {:noreply, push_patch(socket, to: search_path(q, params, 1))}
    else
      {:noreply, socket}
    end
  end

  # A hand-made event with an unknown name or a wrong shape changes nothing.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp inline_filter_presence(q) do
    case Query.parse(q) do
      {:ok, %{filters: filters}} ->
        {Enum.any?(filters, &String.starts_with?(&1, "in:")),
         Enum.any?(filters, &String.starts_with?(&1, "from:"))}

      _ ->
        {false, false}
    end
  end

  defp result_excerpt(%{message: %{body: "", uploads: uploads}}, _words) do
    Enum.map_join(uploads, ", ", & &1.original_name)
  end

  defp result_excerpt(%{message: %{body: body}, mentions: mentions}, words) do
    plain =
      case PlainText.from_markdown(body) do
        "" -> String.trim(body)
        text -> text
      end

    SearchHighlight.excerpt(plain, words, mentions)
  end

  defp result_count(1), do: "1 result"
  defp result_count(n), do: "#{n} results"

  defp empty_text(_query, missing) when is_binary(missing), do: ~s(No room named "#{missing}".)
  defp empty_text("", nil), do: "No messages match those filters."

  defp empty_text(query, nil),
    do: ~s(No messages match "#{query}" here. Check the spelling, or try fewer words.)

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
