defmodule Techat.Names do
  @moduledoc """
  The rule for a name people read: a member's display name and a room's
  name. It must be there, fit in 80 characters, hold no control characters
  and no bidi controls (which can make a name display reversed or reorder
  the text around it), and have at least one letter, digit or symbol.
  Spaces and zero-width characters are trimmed from the ends; inside a name
  the joiners stay, because emoji and some scripts need them.
  """

  import Ecto.Changeset

  @max 80

  # Bidi embeddings, overrides and isolates, and the directional marks.
  @direction_marks ~r/[\x{202A}-\x{202E}\x{2066}-\x{2069}\x{200E}\x{200F}\x{061C}]/u
  @edge_blanks ~r/^[\s\x{200B}\x{200C}\x{200D}\x{FEFF}]+|[\s\x{200B}\x{200C}\x{200D}\x{FEFF}]+$/u

  @doc "Trims and validates the name in `field` of a changeset."
  def validate(changeset, field) do
    changeset
    |> update_change(field, &trim/1)
    |> validate_required([field], message: "Enter a name.")
    |> validate_length(field, max: @max, message: "Use #{@max} characters or fewer.")
    |> validate_change(field, fn ^field, name ->
      cond do
        not String.valid?(name) or name =~ ~r/[[:cntrl:]]/u ->
          [{field, "Remove the control characters."}]

        name =~ @direction_marks ->
          [{field, "Remove the invisible direction marks."}]

        not (name =~ ~r/[\p{L}\p{N}\p{S}]/u) ->
          [{field, "Use at least one letter, digit or emoji."}]

        true ->
          []
      end
    end)
  end

  @doc "A name with spaces and zero-width characters trimmed from both ends."
  def trim(value) when is_binary(value) do
    if String.valid?(value), do: String.replace(String.trim(value), @edge_blanks, ""), else: value
  end

  def trim(value), do: value
end
