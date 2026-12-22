defmodule Techat.Push.Payload do
  @moduledoc """
  The JSON a notification carries, which the service worker shows: a title
  (who, and where), a short body, the icon, the tag that lets a later push
  for the same conversation replace it, and the address to open, always a
  path on this install, and the person's unread total (`unread`) for the
  installed app's icon when it is known. The body is the start of the text as plain words, at
  most 120 characters; a direct message's or private room's text is left out
  when the person has turned "show message text" off. The whole payload stays
  well under the 3,000 bytes every push service accepts.
  """

  @text_max 120
  @text_max_bytes 480
  @max_bytes 3_000
  @icon "/images/icon-192.png"

  # Bidi embeddings, overrides, isolates and marks, which can make a title
  # display reversed or pass for another name, and the zero-width space,
  # non-joiner and byte order mark. The zero-width joiner stays: emoji need it.
  @invisible ~r/[\x{202A}-\x{202E}\x{2066}-\x{2069}\x{200E}\x{200F}\x{061C}\x{200B}\x{200C}\x{FEFF}]/u

  @doc "The largest payload ever sent, in bytes."
  def max_bytes, do: @max_bytes

  @doc """
  The payload for a target of `Techat.Push.Notifications`, standing for
  `count` events in its conversation, for a person whose `show_text` is as
  given and whose unread total is `badge` (left out when nil).
  """
  def build(target, count, show_text?, badge \\ nil) do
    target |> fields(count, show_text?) |> put_badge(badge) |> encode()
  end

  @doc """
  What `build/4` sends, as a map before it is encoded and without the
  unread total: `"title"`, `"body"`, `"url"`, `"tag"` and `"icon"`. The
  desktop app's feed (`Techat.Push.DesktopFeed`) shows exactly these.
  """
  def fields(target, count, show_text?) do
    text = if show_text? or not private_room?(target.room), do: plain(target.text), else: nil
    text = Enum.join(Enum.reject([text, target[:suffix]], &(&1 in [nil, ""])), ": ")

    body =
      cond do
        count > 1 and text != "" -> "#{count} new messages. Latest: #{text}"
        count > 1 -> "#{count} new messages"
        text != "" -> text
        target.kind == :direct_messages -> "New direct message"
        true -> "Open techat to read it."
      end

    %{
      "title" => target.title |> visible() |> cut(),
      "body" => body |> visible() |> cut(),
      "url" => path!(target.url),
      "tag" => target.tag,
      "icon" => @icon
    }
  end

  defp put_badge(map, badge) when is_integer(badge) and badge >= 0,
    do: Map.put(map, "unread", badge)

  defp put_badge(map, _badge), do: map

  @doc "The payload of a test notification."
  def test do
    encode(%{
      "title" => "techat",
      "body" => "Notifications are working on this device.",
      "url" => "/settings/notifications",
      "tag" => "test",
      "icon" => @icon
    })
  end

  defp encode(map) do
    json = Jason.encode!(map)
    if byte_size(json) <= @max_bytes, do: json, else: Jason.encode!(%{map | "body" => ""})
  end

  defp private_room?(%{kind: kind}), do: kind in ["private", "direct"]
  defp private_room?(_room), do: true

  defp plain(nil), do: nil
  defp plain(markdown), do: Techat.Search.PlainText.from_markdown(markdown)

  @doc """
  Text as a notification shows it: without the characters in `@invisible`,
  and with each run of control characters one space. The desktop app does
  the same to what a page hands it (`desktop/src-tauri/src/notify.rs`).
  """
  def visible(text) when is_binary(text) do
    text
    |> String.replace(@invisible, "")
    |> String.replace(~r/[[:cntrl:]]+/u, " ")
    |> String.trim()
  end

  @doc """
  Cuts text to #{@text_max} characters and #{@text_max_bytes} bytes, ending
  with an ellipsis when it was cut.
  """
  def cut(text) when is_binary(text) do
    if String.length(text) <= @text_max and byte_size(text) <= @text_max_bytes do
      text
    else
      text
      |> String.graphemes()
      |> Enum.reduce_while({[], 0, 0}, fn g, {acc, n, bytes} ->
        if n + 1 > @text_max - 1 or bytes + byte_size(g) > @text_max_bytes - 3,
          do: {:halt, {acc, n, bytes}},
          else: {:cont, {[g | acc], n + 1, bytes + byte_size(g)}}
      end)
      |> elem(0)
      |> Enum.reverse()
      |> Enum.join()
      |> String.trim_trailing()
      |> Kernel.<>("…")
    end
  end

  @doc """
  The address to open, checked to be a path on this install: it starts
  with one `/`, never `//` or `/\\`, and holds no control characters.
  Anything else is the home page.
  """
  def path!(url) when is_binary(url) do
    if Regex.match?(~r{\A/(?![/\\])[^\x00-\x20\x7F\\]*\z}, url), do: url, else: "/"
  end

  def path!(_url), do: "/"
end
