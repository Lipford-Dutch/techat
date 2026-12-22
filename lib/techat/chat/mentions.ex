defmodule Techat.Chat.Mentions do
  @moduledoc """
  `@name` mentions. When a message is saved, `@` followed by the name of a
  member of its room becomes a mention of that member's id, stored in
  `mentions`; text that names nobody in the room stays text. The saved HTML
  marks each mention with the member's id, and `html/1` fills in their
  current name when the message is shown, so a rename never breaks one.
  Also the mentions page: the messages that mention a member.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}
  alias Techat.Chat.{Access, Membership, Mention, Message, Room, ThreadFollow}

  @page_size 50
  # The most members whose names a message is checked against, by name.
  @candidate_limit 5_000
  # The most mentions one message makes; the rest stay text.
  @max_mentions 50
  # The longest name, in characters (see `Techat.Names`).
  @name_max 80

  # Private-use characters that mark a resolved mention while the Markdown is
  # parsed. Any a person types are removed first, so only ours remain.
  @open "\u{E000}"
  @close "\u{E001}"
  @marks ~r/[\x{E000}\x{E001}]/u
  @marked ~r/\x{E000}(\d+)\x{E001}/u
  @span ~r/<span class="mention" data-mention="(\d+)">[^<]*<\/span>/
  # An @ that starts a word: not after a letter, digit or underscore (so not
  # an email), nor a slash or URL punctuation (so not inside a link).
  @at ~r/(?<![\p{L}\p{N}_\/?=&:#])@/u

  @doc "How many mentions one page of the mentions page holds."
  def page_size, do: @page_size

  @doc "The most mentions one message makes."
  def max_mentions, do: @max_mentions

  @doc false
  # The active members of the room a message by `author_id` can mention, as
  # `{id, name}` by id, or none when the body has no word-start "@" (no query
  # then). The author is left out: nobody mentions themselves.
  def candidates(room_id, author_id, body) when is_binary(body) do
    if Regex.match?(@at, body) do
      from(m in Member,
        join: ms in Membership,
        on: ms.member_id == m.id and ms.room_id == ^room_id,
        where: is_nil(m.deactivated_at) and m.id != ^author_id,
        order_by: [asc: m.id],
        select: {m.id, m.name},
        limit: @candidate_limit
      )
      |> Repo.all()
    else
      []
    end
  end

  def candidates(_room_id, _author_id, _body), do: []

  @doc false
  # Removes the private-use marks from text before it is resolved.
  def strip_marks(text), do: String.replace(text, @marks, "")

  @doc false
  # One pass over the raw body: each word-start "@" followed by a
  # candidate's name (case-insensitive, the longest name, ending where a word
  # does) becomes a numbered mark the Markdown parser cannot split. Returns
  # `{marked_text, refs, capped?}`, where `refs` maps each mark's number to
  # `{member_id, name, typed}`; `capped?` says mentions past the limit were
  # left as text. Two members with the same name: the lower id.
  def resolve(text, []), do: {text, %{}, false}

  def resolve(text, candidates) do
    index = build_index(candidates)
    [first | rest] = Regex.split(@at, text)

    {parts, refs, _n, capped?} =
      Enum.reduce(rest, {[first], %{}, 0, false}, fn part, {parts, refs, n, capped?} ->
        case match(part, index) do
          nil ->
            {["@" <> part | parts], refs, n, capped?}

          _found when n >= @max_mentions ->
            {["@" <> part | parts], refs, n, true}

          {{id, name}, size} ->
            {typed, after_name} = String.split_at(part, size)
            mark = @open <> Integer.to_string(n) <> @close

            {[after_name, mark | parts], Map.put(refs, n, {id, name, "@" <> typed}), n + 1,
             capped?}
        end
      end)

    {parts |> Enum.reverse() |> IO.iodata_to_binary(), refs, capped?}
  end

  defp build_index(candidates) do
    Enum.reduce(candidates, %{names: %{}, prefixes: MapSet.new()}, fn {id, name}, index ->
      key = name |> String.graphemes() |> Enum.map_join(&String.downcase/1)
      prefixes = key |> String.graphemes() |> Enum.scan(&(&2 <> &1)) |> MapSet.new()

      %{
        # The first (lowest id) of two equal names keeps it.
        names: Map.put_new(index.names, key, {id, name}),
        prefixes: MapSet.union(index.prefixes, prefixes)
      }
    end)
  end

  # The longest candidate name the text starts with, as `{{id, name}, graphemes}`.
  defp match(text, index), do: match(text, index, "", 0, nil)

  defp match(_text, _index, _acc, size, best) when size >= @name_max, do: best

  defp match(text, index, acc, size, best) do
    case String.next_grapheme(text) do
      nil ->
        best

      {grapheme, rest} ->
        acc = acc <> String.downcase(grapheme)

        if MapSet.member?(index.prefixes, acc) do
          best =
            case index.names do
              %{^acc => found} -> if boundary?(rest), do: {found, size + 1}, else: best
              _ -> best
            end

          match(rest, index, acc, size + 1, best)
        else
          best
        end
    end
  end

  defp boundary?(rest) do
    case String.next_grapheme(rest) do
      nil -> true
      {char, _} -> not (char =~ ~r/^[\p{L}\p{N}_]$/u)
    end
  end

  @doc false
  # Puts the typed text back for marks where a mention does not count: in
  # code, raw HTML and link addresses.
  def restore(text, refs) when is_binary(text) do
    Regex.replace(@marked, text, fn whole, n ->
      case Map.fetch(refs, String.to_integer(n)) do
        {:ok, {_id, _name, typed}} -> typed
        :error -> whole
      end
    end)
  end

  def restore(other, _refs), do: other

  @doc false
  # Turns the marks left in rendered HTML into mention spans; returns the
  # HTML and the ids mentioned.
  def unmark(html, refs) do
    ids =
      @marked
      |> Regex.scan(html, capture: :all_but_first)
      |> Enum.flat_map(fn [n] ->
        case Map.fetch(refs, String.to_integer(n)) do
          {:ok, {id, _name, _typed}} -> [id]
          :error -> []
        end
      end)
      |> Enum.uniq()

    html =
      Regex.replace(@marked, html, fn _, n ->
        case Map.fetch(refs, String.to_integer(n)) do
          {:ok, {id, name, _typed}} -> span(Integer.to_string(id), name)
          :error -> ""
        end
      end)

    {html, ids}
  end

  @doc """
  A message's HTML with each mention showing the member's current name. The
  message needs `mentions: :member` preloaded; without it the names are the
  ones it was saved with.
  """
  def html(%Message{body_html: nil}), do: ""

  def html(%Message{body_html: html, mentions: mentions}) when is_list(mentions) do
    names =
      Map.new(mentions, fn mention -> {Integer.to_string(mention.member_id), mention.member} end)

    Regex.replace(@span, html, fn whole, id ->
      case names do
        %{^id => %Member{name: name}} -> span(id, name)
        _ -> whole
      end
    end)
  end

  def html(%Message{body_html: html}), do: html

  @doc "True when the message mentions this member. Needs `mentions` preloaded."
  def mentions?(%Message{mentions: mentions}, member_id) when is_list(mentions),
    do: Enum.any?(mentions, &(&1.member_id == member_id))

  def mentions?(_message, _member_id), do: false

  defp span(id, name) do
    escaped = name |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
    ~s(<span class="mention" data-mention="#{id}">@#{escaped}</span>)
  end

  @doc false
  # Replaces a message's mentions with these member ids. Runs in the
  # transaction that saves the message.
  # A mention that stays keeps its row (and id), so an edit does not make
  # an agent's `list_mentions_after/2` return it again.
  def put_mentions(%Message{id: message_id}, ids) do
    Repo.delete_all(
      from(m in Mention, where: m.message_id == ^message_id and m.member_id not in ^ids)
    )

    now = DateTime.utc_now(:second)
    rows = for id <- ids, do: %{message_id: message_id, member_id: id, inserted_at: now}
    Repo.insert_all(Mention, rows, on_conflict: :nothing)
    :ok
  end

  @doc false
  # Each member a thread reply mentions follows its thread (M4's
  # `Techat.Chat.Threads.follow_thread/2`, acting as that member, so it
  # checks they may read it).
  def follow_mentioned(%Message{parent_id: nil}, _ids), do: :ok
  def follow_mentioned(_message, []), do: :ok

  def follow_mentioned(%Message{} = reply, ids) do
    from(m in Member, where: m.id in ^ids and is_nil(m.deactivated_at))
    |> Repo.all()
    |> Enum.each(&Techat.Chat.Threads.follow_thread(Scope.for_member(&1), reply.id))
  end

  @doc """
  One page of the messages that mention the member, newest first, as
  `{:ok, messages, more?}`; `before: id` gives the page older than that
  message. Only from rooms the member still belongs to and may read, and
  never a removed message.
  """
  def list_mentions(%Scope{} = scope, opts \\ []) do
    with {:ok, before} <- cursor(opts[:before]) do
      me = scope.member.id

      messages =
        from(m in Message,
          join: mn in Mention,
          on: mn.message_id == m.id and mn.member_id == ^me,
          join: r in subquery(Access.readable_rooms(scope)),
          on: r.id == m.room_id,
          join: ms in Membership,
          on: ms.room_id == m.room_id and ms.member_id == ^me,
          where: is_nil(m.deleted_at),
          where: ^before == 0 or m.id < ^before,
          order_by: [desc: m.id],
          limit: ^(@page_size + 1),
          preload: [author: :owner, mentions: :member, room: :members]
        )
        |> Repo.all()

      {:ok, Enum.take(messages, @page_size), length(messages) > @page_size}
    end
  end

  @doc """
  One message that mentions the member, as the mentions page lists it, or
  `{:error, :not_found}` (not a mention of theirs, removed, or in a room
  they no longer read). For a mention that has just arrived.
  """
  def get_mention(%Scope{} = scope, id) do
    with {:ok, id} <- Techat.Accounts.parse_id(id),
         %Message{} = message <- Repo.one(from(m in mentions_query(scope), where: m.id == ^id)) do
      {:ok, message}
    else
      _ -> {:error, :not_found}
    end
  end

  # The messages that mention the member, in rooms they belong to and may
  # read, not removed, with what the page shows preloaded.
  defp mentions_query(%Scope{member: %Member{id: me}} = scope) do
    from(m in Message,
      join: mn in Mention,
      on: mn.message_id == m.id and mn.member_id == ^me,
      join: r in subquery(Access.readable_rooms(scope)),
      on: r.id == m.room_id,
      join: ms in Membership,
      on: ms.room_id == m.room_id and ms.member_id == ^me,
      where: is_nil(m.deleted_at),
      preload: [author: :owner, mentions: :member, room: :members]
    )
  end

  @doc """
  Of these message ids, those that mention the member and that they have
  not read: past their read mark in the room, or, for a reply only in a
  direct message's thread, past their mark in that thread (the same rule
  the sidebar's Mentions count follows, `Techat.Chat.Unread`).
  """
  def unread_ids(%Scope{} = scope, ids) when is_list(ids) do
    ids = Enum.filter(ids, &is_integer/1)

    if ids == [] do
      MapSet.new()
    else
      from([m] in unread_query(scope), where: m.id in ^ids, select: m.id)
      |> Repo.all()
      |> MapSet.new()
    end
  end

  def unread_ids(_scope, _ids), do: MapSet.new()

  @doc """
  Marks read every mention the member has not read: each room up to its
  newest unread mention, and each direct message's thread with an unread
  mention in it. The sidebar's Mentions count goes to zero. A room's read
  mark is one position, so every earlier message in that room is read too
  and the room's unread count goes down with it, as scrolling to the
  mention in the room would.
  """
  def mark_all_read(%Scope{} = scope) do
    scope |> unread_query() |> mark(scope)
  end

  def mark_all_read(_scope), do: :ok

  @doc """
  Marks one mention read, as opening it does: its room up to that message
  (so the earlier messages in that room are read too, and its unread count
  goes down with it), or, for a reply only in a direct message's thread,
  that thread. Nothing happens for a message that is not an unread mention
  of the member.
  """
  def mark_read(%Scope{} = scope, id) do
    case Techat.Accounts.parse_id(id) do
      {:ok, id} -> from([m] in unread_query(scope), where: m.id == ^id) |> mark(scope)
      _ -> :ok
    end
  end

  def mark_read(_scope, _id), do: :ok

  defp mark(query, scope) do
    rows =
      from([m, _mn, r] in query,
        select: {m.room_id, m.id, m.parent_id, r.kind, m.also_in_room}
      )
      |> Repo.all()

    {threads, rooms} = Enum.split_with(rows, &thread_only_direct?/1)

    rooms
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.each(fn {room_id, ids} ->
      Techat.Chat.Unread.mark_read(scope, %Room{id: room_id}, Enum.max(ids))
    end)

    threads
    |> Enum.map(&elem(&1, 2))
    |> Enum.uniq()
    |> Enum.each(fn parent_id ->
      case Repo.get(Message, parent_id) do
        %Message{} = parent -> Techat.Chat.Threads.mark_thread_read(scope, parent)
        nil -> :ok
      end
    end)

    :ok
  end

  # A reply only in its thread, in a direct message: read in its thread.
  defp thread_only_direct?({_room_id, _id, parent_id, kind, also_in_room}),
    do: kind == "direct" and not is_nil(parent_id) and also_in_room not in [true, 1]

  # Mentions of the member by someone else that they have not read; the
  # bindings are the message, the mention, the room, the membership and
  # the thread follow.
  defp unread_query(%Scope{member: %Member{id: me}} = scope) do
    thread_only =
      dynamic([m, _mn, r], r.kind == "direct" and not is_nil(m.parent_id) and not m.also_in_room)

    unread =
      dynamic(
        [m, _mn, _r, ms, f],
        (^thread_only and not is_nil(f.member_id) and m.id > f.last_read_reply_id) or
          (not (^thread_only) and m.id > coalesce(ms.last_read_message_id, 0))
      )

    from(m in Message,
      join: mn in Mention,
      on: mn.message_id == m.id and mn.member_id == ^me,
      join: r in subquery(Access.readable_rooms(scope)),
      on: r.id == m.room_id,
      join: ms in Membership,
      on: ms.room_id == m.room_id and ms.member_id == ^me,
      left_join: f in ThreadFollow,
      on: f.parent_id == m.parent_id and f.member_id == ^me and f.following,
      where: is_nil(m.deleted_at) and m.author_id != ^me,
      where: ^unread
    )
  end

  @doc """
  For an agent between steps of its work: the messages that mention it
  after a cursor, oldest first, at most `limit` (1 to 100), as `{:ok,
  [{cursor, message}], next, more?}`. The cursor is a mention's id; `next`
  is the one to pass back (the cursor given when nothing is new), so each
  mention comes once; `more?` says more are waiting past this page. Only from rooms the member may read and still belongs to,
  never a removed message, each with its room.
  """
  def list_mentions_after(%Scope{} = scope, after_cursor, limit \\ 20) do
    with {:ok, after_id} <- cursor(after_cursor) do
      me = scope.member.id
      limit = limit |> max(1) |> min(100)

      rows =
        from(mn in Mention,
          join: m in Message,
          on: m.id == mn.message_id,
          join: r in subquery(Access.readable_rooms(scope)),
          on: r.id == m.room_id,
          join: ms in Membership,
          on: ms.room_id == m.room_id and ms.member_id == ^me,
          where: mn.member_id == ^me and mn.id > ^after_id,
          where: is_nil(m.deleted_at),
          order_by: [asc: mn.id],
          limit: ^(limit + 1),
          select: {mn.id, m}
        )
        |> Repo.all()

      more? = length(rows) > limit
      rows = Enum.take(rows, limit)

      messages = rows |> Enum.map(&elem(&1, 1)) |> Repo.preload([:room | Message.shown()])
      found = Enum.zip(Enum.map(rows, &elem(&1, 0)), messages)
      next = if found == [], do: after_id, else: found |> List.last() |> elem(0)
      {:ok, found, next, more?}
    end
  end

  defp cursor(nil), do: {:ok, 0}
  defp cursor(0), do: {:ok, 0}
  defp cursor("0"), do: {:ok, 0}

  defp cursor(id) do
    case Techat.Accounts.parse_id(id) do
      {:ok, id} -> {:ok, id}
      _ -> {:error, :bad_cursor}
    end
  end
end
