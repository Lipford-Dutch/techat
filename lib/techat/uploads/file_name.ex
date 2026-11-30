defmodule Techat.Uploads.FileName do
  @moduledoc """
  Makes the name a browser sent with a file safe to keep and show. It is
  never used as a path, but it is shown in the room and offered as the name
  of a download, so it follows the rule for names people read
  (`Techat.Names`): no control characters, no bidi controls, something
  visible. Rather than refuse a file for its name, the name is cleaned:
  slashes become `_`, invisible and control characters go, and a long name
  is shortened keeping its extension. A name with nothing left is `file`.
  """

  @max_chars 120
  @max_bytes 360
  @fallback "file"

  @doc "The longest name kept, in characters."
  def max_chars, do: @max_chars

  @doc "A cleaned name, always a non-empty string."
  def clean(name) when is_binary(name) do
    name =
      name
      |> String.replace_invalid("_")
      |> String.replace(~r/[\/\\]/, "_")
      |> String.replace(~r/[\p{Cc}]/u, "")
      |> Techat.Names.strip_direction_marks()
      |> Techat.Names.trim()
      |> shorten()

    if name in [".", ".."] or not Techat.Text.visible?(name), do: @fallback, else: name
  end

  def clean(_), do: @fallback

  defp shorten(name) do
    if String.length(name) <= @max_chars and byte_size(name) <= @max_bytes do
      name
    else
      ext = Path.extname(name)
      ext = if String.length(ext) in 2..16, do: ext, else: ""
      base = String.slice(name, 0, String.length(name) - String.length(ext))

      take(
        String.graphemes(base),
        "",
        @max_chars - String.length(ext),
        @max_bytes - byte_size(ext)
      ) <> ext
    end
  end

  # Whole characters only, so a letter never loses its accents halfway.
  defp take([g | rest], acc, chars, bytes) do
    if chars >= 1 and byte_size(g) <= bytes,
      do: take(rest, acc <> g, chars - 1, bytes - byte_size(g)),
      else: acc
  end

  defp take([], acc, _chars, _bytes), do: acc
end
