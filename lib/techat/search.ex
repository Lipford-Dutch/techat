defmodule Techat.Search do
  @moduledoc """
  Finding what was said. `search/3` takes the member acting, the words they
  typed and optional filters, and returns a page of messages, newest first,
  from the rooms that member may read right now (`Techat.Chat.Access`). The
  room rule is part of the query itself, so nothing is filtered afterwards
  and a message from a room the member cannot read never leaves the database.

  Nothing here is specific to the web: the HTTP API and MCP endpoint (M6, M7)
  call `search/3` the same way a LiveView does and show the same results.
  The index is kept by `Techat.Search.Index`.
  """

  import Ecto.Query, warn: false
  alias Techat.Repo
  alias Techat.Accounts.{Member, Scope}
  alias Techat.Chat.{Access, Message, Room}
  alias Techat.Search.{Index, Query, SearchLimiter}

  @page_size 20
  @max_page 500

  @doc "How many results one page holds."
  def page_size, do: @page_size

  @doc "The most characters a search may have."
  defdelegate max_chars, to: Query

  @doc "Drops the index and builds it again from the messages; `{:ok, count}`."
  defdelegate rebuild, to: Index

  @doc """
  Searches the messages the member may read.

  Options:

    * `:room` - only this room (a `%Room{}` or its id)
    * `:author` - only messages by this member (a `%Member{}` or its id)
    * `:page` - 1 for the first page, the default

  Returns `{:ok, %{results: messages, page: n, more?: boolean, words: words}}`
  where each message has its `:author`, `:room` and `:mentions` (with their members) loaded and `words` are the
  folded words searched for, to mark in the text. Otherwise `{:error, reason}`:

    * `:blank` - nothing to search for: no word, or only symbols
    * `:too_long` - more than #{Query.max_chars()} characters or too many words
    * `:too_fast` - past the rate in `Techat.Search.SearchLimiter`
    * `:not_found` - there is no member acting

  The typed text is only ever words and quoted phrases: `OR`, `NEAR`, `*`, a
  quote or a colon in it are plain characters, never search syntax.
  """
  def search(scope, text, opts \\ [])

  def search(%Scope{member: %Member{id: member_id}} = scope, text, opts) do
    with {:ok, parsed} <- Query.parse(text),
         :ok <- SearchLimiter.hit(member_id) do
      page = page(opts[:page])

      case filters(opts) do
        {:ok, filters} ->
          rows = Repo.all(matches(scope, parsed.match, filters, page))
          {results, more} = Enum.split(rows, @page_size)
          results = Repo.preload(results, [:room, :uploads, author: :owner, mentions: :member])
          {:ok, %{results: results, page: page, more?: more != [], words: parsed.words}}

        :none ->
          {:ok, %{results: [], page: page, more?: false, words: parsed.words}}
      end
    end
  end

  def search(_scope, _text, _opts), do: {:error, :not_found}

  @doc "The query behind `search/3`, for its plan. Not for callers."
  def matches(scope, match, filters, page) do
    from(f in "messages_fts",
      join: m in Message,
      on: m.id == f.rowid,
      join: r in subquery(Access.readable_rooms(scope)),
      on: r.id == m.room_id,
      where: fragment("messages_fts MATCH ?", ^match),
      where: is_nil(m.deleted_at),
      order_by: [desc: f.rowid],
      limit: ^(@page_size + 1),
      offset: ^((page - 1) * @page_size),
      select: m
    )
    |> filter(:room, filters[:room])
    |> filter(:author, filters[:author])
  end

  defp filter(query, _kind, nil), do: query
  defp filter(query, :room, id), do: where(query, [_f, m], m.room_id == ^id)
  defp filter(query, :author, id), do: where(query, [_f, m], m.author_id == ^id)

  # The filters as ids. A filter that is not an id answers `:none`: it names
  # nothing, so nothing matches.
  defp filters(opts) do
    room = filter_id(opts[:room])
    author = filter_id(opts[:author])

    if room == :none or author == :none,
      do: :none,
      else: {:ok, [room: room, author: author]}
  end

  defp filter_id(nil), do: nil
  defp filter_id(%Room{id: id}), do: id
  defp filter_id(%Member{id: id}), do: id

  defp filter_id(value) do
    case Techat.Accounts.parse_id(value) do
      {:ok, id} -> id
      _ -> :none
    end
  end

  defp page(page) when is_integer(page) and page >= 1, do: min(page, @max_page)
  defp page(_), do: 1

  @doc """
  The members a search can be limited to ("from"): active members by name,
  at most 200. Empty when the member acting is not active. See also
  `list_former_authors/1`.
  """
  def list_authors(%Scope{member: %Member{}} = scope) do
    if Access.active?(scope) do
      from(m in Member,
        where: is_nil(m.deactivated_at),
        order_by: [asc: m.name],
        limit: 200,
        preload: :owner
      )
      |> Repo.all()
    else
      []
    end
  end

  def list_authors(_scope), do: []

  @doc """
  Deactivated members who wrote a message the member may read, by name, at
  most 200: people whose old messages can still be filtered by author. Only
  those with such a message are listed, so no name appears that the member
  has not already seen beside a message.
  """
  def list_former_authors(%Scope{member: %Member{}} = scope) do
    readable = from(r in Access.readable_rooms(scope), select: r.id)

    from(m in Member,
      as: :member,
      where: not is_nil(m.deactivated_at),
      where:
        exists(
          from(msg in Message,
            where: msg.author_id == parent_as(:member).id and msg.room_id in subquery(readable),
            where: is_nil(msg.deleted_at)
          )
        ),
      order_by: [asc: m.name],
      limit: 200,
      preload: :owner
    )
    |> Repo.all()
  end

  def list_former_authors(_scope), do: []
end
