defmodule Techat.Names do
  @moduledoc """
  The rule for a name people read: a member's display name and a room's
  name. It must be there, fit in 80 characters and 320 bytes (one character
  can be many bytes when combining marks pile up), hold no control characters,
  no middle dot or look-alike (the agent badge's separator) and no bidi
  controls (which can make a name display reversed or reorder
  the text around it), and have at least one letter, digit or symbol that
  is not a filler character (see `Techat.Text`).
  Spaces and zero-width characters are trimmed from the ends; inside a name
  the joiners stay, because emoji and some scripts need them.
  """

  import Ecto.Changeset

  @max 80
  @max_bytes 320

  # Bidi embeddings, overrides and isolates, and the directional marks.
  @direction_marks ~r/[\x{202A}-\x{202E}\x{2066}-\x{2069}\x{200E}\x{200F}\x{061C}]/u
  # The middle dot and the characters that look like it. The agent badge
  # reads "Claude · Sam", so no name may hold one: a person named "Claude ·
  # Sam" would read exactly like an agent.
  @middle_dots ~r/[\x{00B7}\x{2022}\x{2219}\x{22C5}\x{30FB}\x{FF65}]/u
  @edge_blanks ~r/^[\s\x{200B}\x{200C}\x{200D}\x{FEFF}]+|[\s\x{200B}\x{200C}\x{200D}\x{FEFF}]+$/u

  @doc """
  Trims and validates the name in `field` of a changeset. `max:` sets a
  shorter limit in characters (a work label's 40); the byte cap is four
  times it.
  """
  def validate(changeset, field, opts \\ []) do
    max = Keyword.get(opts, :max, @max)
    max_bytes = if max == @max, do: @max_bytes, else: max * 4

    changeset
    |> update_change(field, &trim/1)
    |> validate_required([field], message: "Enter a name.")
    |> validate_length(field, max: max, message: "Use #{max} characters or fewer.")
    |> validate_length(field,
      max: max_bytes,
      count: :bytes,
      message: "This name is too long to save. Use fewer or simpler characters."
    )
    |> validate_change(field, fn ^field, name ->
      cond do
        not String.valid?(name) or name =~ ~r/[[:cntrl:]]/u ->
          [{field, "Remove the control characters."}]

        name =~ @direction_marks ->
          [{field, "Remove the invisible direction marks."}]

        name =~ @middle_dots ->
          [{field, "Remove the middle dot (·). It is kept for agent badges, \"Claude · Sam\"."}]

        not (Techat.Text.without_invisible(name) =~ ~r/[\p{L}\p{N}\p{S}]/u) ->
          [{field, "Use at least one letter, digit or emoji."}]

        true ->
          []
      end
    end)
  end

  @doc "The text with bidi controls and direction marks taken out."
  def strip_direction_marks(value) when is_binary(value),
    do: String.replace(value, @direction_marks, "")

  @doc "A name with spaces and zero-width characters trimmed from both ends."
  def trim(value) when is_binary(value) do
    if String.valid?(value), do: String.replace(String.trim(value), @edge_blanks, ""), else: value
  end

  def trim(value), do: value
end
