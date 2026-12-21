defmodule Techat.Search.Query do
  @moduledoc """
  Turns what a member typed into an FTS5 query. The member's text is only
  ever words and "quoted phrases": each is cut down to its letters and
  digits and written back inside double quotes, so `OR`, `NEAR`, `*`, `-`,
  `:`, `(` and a lone quote mean nothing to FTS5 and cannot raise an error
  or search wider. All the words must be in the message (FTS5 reads quoted
  phrases side by side as AND).

  The words go to FTS5 as typed: its `unicode61` tokenizer folds the query
  exactly as it folded the index, which is not what `fold/1` could do for
  every script (it keeps the marks of й, ά and が, and splits words at the
  vowel signs of Hindi). Both sides are in Unicode's composed form (NFC), so
  a word typed as a letter and a combining mark, or a Korean one typed as
  its parts, is the same word (`Techat.Search.PlainText`).
  """

  @max_chars 200
  @max_bytes 1_000
  @max_terms 12

  # A quoted phrase, or else a run of anything but spaces and quotes. A lone
  # quote matches neither and is skipped.
  @term ~r/(?<!\S)(?:from:"[^"]+"|from:[^\s"]+|in:#?"[^"]+"|in:[^\s"]+|has:file)(?=\s|$)|"[^"]*"|[^\s"]+/u
  @word ~r/[\p{L}\p{N}\p{M}]+/u

  @doc "The most characters a search may have."
  def max_chars, do: @max_chars

  @doc """
  Parses the typed text. `{:ok, %{match: fts5_query, words: [folded word]}}`,
  or `{:error, :blank}` when no word is left and `{:error, :too_long}` when
  there is too much text or too many terms to be worth searching.
  """
  def parse(text) when is_binary(text) do
    cond do
      byte_size(text) > @max_bytes -> {:error, :too_long}
      not String.valid?(text) -> {:error, :blank}
      String.length(text) > @max_chars -> {:error, :too_long}
      true -> terms(text)
    end
  end

  def parse(_), do: {:error, :blank}

  defp terms(text) do
    tokens = Regex.scan(@term, String.normalize(text, :nfc)) |> List.flatten()
    {filters, text} = Enum.split_with(tokens, &filter?/1)
    terms = text |> Enum.map(&words/1) |> Enum.reject(&(&1 == []))

    cond do
      terms == [] and filters == [] ->
        {:error, :blank}

      length(terms) + length(filters) > @max_terms ->
        {:error, :too_long}

      true ->
        {:ok,
         %{
           filters: filters,
           match: Enum.map_join(terms, " ", &~s("#{Enum.join(&1, " ")}")),
           words: terms |> List.flatten() |> Enum.map(&fold/1) |> Enum.uniq()
         }}
    end
  end

  defp filter?("has:file"), do: true
  defp filter?("from:" <> _ = token), do: from_filter(token) != ""
  defp filter?("in:" <> _ = token), do: room_filter(token) != ""
  defp filter?(_), do: false

  @doc "The room slug or name carried by an `in:` filter token, without quotes or a leading `#`."
  def room_filter("in:" <> value) do
    value
    |> String.trim_leading("#")
    |> String.trim(~s("))
    |> String.trim_leading("#")
    |> String.trim()
  end

  @doc "The member name carried by a `from:` filter token, without quotes or a leading `@`."
  def from_filter("from:" <> value) do
    value
    |> String.trim(~s("))
    |> String.trim_leading("@")
    |> String.trim()
  end

  @doc "Removes filter tokens with the given prefix (`\"in\"` or `\"from\"`) from a query string."
  def strip_filter(text, prefix) when is_binary(text) and prefix in ["in", "from"] do
    pattern =
      case prefix do
        "in" -> ~r/(?<!\S)in:(?:#?"[^"]+"|[^\s"]+)(?=\s|$)/u
        "from" -> ~r/(?<!\S)from:(?:"[^"]+"|[^\s"]+)(?=\s|$)/u
      end

    text
    |> String.replace(pattern, "")
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
  end

  # The words of one term: letters, digits and their marks only. Marks alone
  # are not a word.
  defp words(term) do
    @word |> Regex.scan(term) |> List.flatten() |> Enum.filter(&(&1 =~ ~r/[\p{L}\p{N}]/u))
  end

  @doc """
  A word as the index sees it, used to find the matched words again when
  showing a result: lower case, with the accents of Latin letters taken off.
  In other scripts only marks that stand apart from their letter are taken
  off (the stress in "за́мок"); й, ά and が are letters of their own.
  """
  def fold(word) do
    word
    |> String.downcase()
    |> String.normalize(:nfd)
    |> String.replace(~r/(\p{Latin})\p{Mn}+/u, "\\1")
    |> String.normalize(:nfc)
    # The combining marks unicode61 drops.
    |> String.replace(~r/[\x{0300}-\x{0331}]/u, "")
    |> String.replace("ς", "σ")
  end
end
