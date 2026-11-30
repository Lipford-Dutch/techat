defmodule Techat.Text do
  @moduledoc """
  Checks on text people type that are shared by messages and names: whether
  anything visible is left once blank-looking characters are taken out.
  """

  # Characters that take space or none but show nothing: zero-width spaces
  # and joiners, the word joiner and BOM, and the "filler" letters and blank
  # pattern some scripts have (Hangul fillers, the blank Braille pattern).
  @invisible ~r/[\s\p{Z}\x{200B}-\x{200D}\x{2060}\x{FEFF}\x{115F}\x{1160}\x{3164}\x{FFA0}\x{2800}\x{180E}]/u

  @doc """
  True when the text holds at least one visible character (a letter, digit,
  punctuation mark or symbol) besides spaces, zero-width and filler
  characters. Combining marks alone do not count.
  """
  def visible?(text) when is_binary(text) do
    String.valid?(text) and String.replace(text, @invisible, "") =~ ~r/[\p{L}\p{N}\p{P}\p{S}]/u
  end

  def visible?(_), do: false

  @doc "The text with blank-looking characters taken out, for further checks."
  def without_invisible(text) when is_binary(text), do: String.replace(text, @invisible, "")
end
