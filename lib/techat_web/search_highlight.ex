defmodule TechatWeb.SearchHighlight do
  @moduledoc """
  Shows the part of a message a search matched, with the matched words in
  `<mark>`. The message's text is escaped first, piece by piece, and the
  marks are added around the escaped pieces, so nothing a member typed can
  become markup. The result is built here and nowhere else; a search never
  hands back HTML to trust.

  A mention in the excerpt (an `@name` of a member the message mentions) is
  drawn as the chip the room shows, `<span class="mention">`, found the same
  way the chat finds it when a message is saved (`Techat.Chat.Mentions`). The
  chat's private-use marks never reach the page: any in the text are removed
  first, and the ones used to find a mention are replaced by the chip.

  A long message is cut to a window around its first match, with an
  ellipsis where text was left out.
  """

  alias Techat.Chat.Mentions
  alias Techat.Search.Query

  @word ~r/[\p{L}\p{N}\p{M}]+/u
  @whole_word ~r/\A[\p{L}\p{N}\p{M}]+\z/u
  @window 300
  @lead 80

  # A mention the chat marked: its number between private-use characters.
  @marked ~r/\x{E000}(\d+)\x{E001}/u

  @doc """
  The text's excerpt as safe HTML. `words` are folded words
  (`Techat.Search.Query.fold/1`); `mentions` are the `{member_id, name}` the
  message mentions.
  """
  def excerpt(text, words, mentions \\ []) when is_binary(text) do
    text = Mentions.strip_marks(text)
    wanted = MapSet.new(words)
    {start, text_length} = window(text, wanted)
    shown = String.slice(text, start, @window)
    {marked, refs, _capped?} = Mentions.resolve(shown, mentions)

    pieces =
      @marked
      |> Regex.split(marked, include_captures: true)
      |> Enum.map(&mention_or_text(&1, refs, wanted))

    {:safe,
     [
       if(start > 0, do: "…", else: ""),
       pieces,
       if(start + @window < text_length, do: "…", else: "")
     ]}
  end

  # A mark becomes a chip; text has its matched words marked.
  defp mention_or_text(piece, refs, wanted) do
    with [_, n] <- Regex.run(@marked, piece),
         {:ok, {id, _name, typed}} <- Map.fetch(refs, String.to_integer(n)) do
      [~s(<span class="mention" data-mention="#{id}">), words(typed, wanted), "</span>"]
    else
      _ -> words(piece, wanted)
    end
  end

  defp words(text, wanted) do
    @word |> Regex.split(text, include_captures: true) |> Enum.map(&piece(&1, wanted))
  end

  # A matched word is marked; anything else is only escaped.
  defp piece(text, wanted) do
    escaped = text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

    if Regex.match?(@whole_word, text) and MapSet.member?(wanted, Query.fold(text)),
      do: ["<mark>", escaped, "</mark>"],
      else: escaped
  end

  # Where the window starts, in characters: a little before the first match.
  defp window(text, wanted) do
    length = String.length(text)

    start =
      @word
      |> Regex.scan(text, return: :index)
      |> Enum.find(fn [{from, len}] ->
        MapSet.member?(wanted, text |> binary_part(from, len) |> Query.fold())
      end)
      |> case do
        [{from, _len}] ->
          max(String.length(binary_part(text, 0, from)) - @lead, 0)

        nil ->
          0
      end

    {if(length <= @window, do: 0, else: start), length}
  end
end
