defmodule Techat.Search.PlainText do
  @moduledoc """
  The words of a message as a reader sees them: the Markdown parsed and only
  its text kept. A link's text is kept and its address is not, the content
  of code is kept and its fence and language are not, and the marks (`**`,
  `#`, `>`, `|`) are gone. This is what the search index holds.
  """

  alias Techat.Chat.{Markdown, Mentions}

  # Nodes that run on inside a line; every other node ends with a space, so
  # "# Title" and the paragraph below it do not run together.
  @inline [
    MDEx.Text,
    MDEx.Code,
    MDEx.Emph,
    MDEx.Strong,
    MDEx.Strikethrough,
    MDEx.Link,
    MDEx.Image,
    MDEx.HtmlInline,
    MDEx.Escaped
  ]

  @doc """
  The plain text of a Markdown body, with runs of spaces made into one. A
  mention is the `@name` that was typed. The private-use characters the chat
  uses to mark mentions while it renders are taken out, as rendering does, so
  they are never indexed. The text is in Unicode's composed form (NFC), as a
  search's words are.
  """
  def from_markdown(markdown) when is_binary(markdown) do
    markdown
    |> Mentions.strip_marks()
    |> Markdown.document()
    |> collect()
    |> IO.iodata_to_binary()
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
    |> String.normalize(:nfc)
  end

  # Every node is a struct. `literal` is its own text and `nodes` its children.
  defp collect(nodes) when is_list(nodes), do: Enum.map(nodes, &collect/1)
  defp collect(%module{}) when module in [MDEx.SoftBreak, MDEx.LineBreak], do: " "

  defp collect(%module{} = node) do
    literal =
      case Map.get(node, :literal) do
        text when is_binary(text) -> text
        _ -> ""
      end

    [literal, collect(Map.get(node, :nodes, [])), if(module in @inline, do: "", else: " ")]
  end

  defp collect(_other), do: []
end
