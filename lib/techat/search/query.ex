defmodule Techat.Search.Query do
  @moduledoc """
  Turns what a member typed into an FTS5 query. The member's text is only
  ever words and "quoted phrases": each is cut down to its letters and
  digits and written back inside double quotes, so `OR`, `NEAR`, `*`, `-`,
  `:`, `(` and a lone quote mean nothing to FTS5 and cannot raise an error
  or search wider. All the words must be in the message (FTS5 reads quoted
  phrases side by side as AND).
  """

  @max_chars 200
  @max_bytes 1_000
  @max_terms 12

  # A quoted phrase, or else a run of anything but spaces and quotes. A lone
  # quote matches neither and is skipped.
  @term ~r/"([^"]*)"|([^\s"]+)/u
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
    terms =
      @term
      |> Regex.scan(text, capture: :all_but_first)
      |> Enum.map(fn captures -> captures |> Enum.join() |> words() end)
      |> Enum.reject(&(&1 == []))

    cond do
      terms == [] ->
        {:error, :blank}

      length(terms) > @max_terms ->
        {:error, :too_long}

      true ->
        {:ok,
         %{
           match: Enum.map_join(terms, " ", &~s("#{Enum.join(&1, " ")}")),
           words: terms |> List.flatten() |> Enum.uniq()
         }}
    end
  end

  # The folded words of one term: letters, digits and their marks only.
  defp words(term), do: @word |> Regex.scan(term) |> List.flatten() |> Enum.map(&fold/1)

  @doc """
  A word as the index sees it: lower case, with accents taken off. Used to
  find the matched words again when showing a result.
  """
  def fold(word) do
    word |> String.downcase() |> String.normalize(:nfd) |> String.replace(~r/\p{Mn}/u, "")
  end
end
