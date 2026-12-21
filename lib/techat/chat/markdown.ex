defmodule Techat.Chat.Markdown do
  @moduledoc """
  Turns a message's Markdown into HTML that is safe to show. Raw HTML is
  shown as text, images become plain links (nothing is fetched from another
  host), links open in a new tab with `rel="noopener noreferrer nofollow"`,
  and only http, https and mailto links survive. The output then goes
  through MDEx's sanitiser, so nothing outside its allowlist reaches a page.
  A single line break (Shift+Enter in the composer) stays a line break, as
  people expect in chat, rather than joining the lines as Markdown would.
  `render/2` also marks `@name` mentions of the given members (see
  `Techat.Chat.Mentions`); mentions in code are left as text.
  """

  alias Techat.Chat.Mentions

  @parse [
    extension: [autolink: true, strikethrough: true, table: true],
    # Raw HTML is escaped and shown as typed, not dropped.
    render: [escape: true]
  ]

  @sanitize [
    url_schemes: ~w(http https mailto),
    url_relative: :deny,
    link_rel: "noopener noreferrer nofollow",
    set_tag_attribute_values: %{"a" => %{"target" => "_blank"}},
    rm_tags: ~w(img),
    rm_tag_attributes: %{
      "code" => ~w(style tabindex),
      "pre" => ~w(style),
      "div" => ~w(style),
      "span" => ~w(style)
    }
  ]

  @doc "The parsed document of a Markdown body, as `MDEx` nodes."
  def document(markdown) when is_binary(markdown), do: MDEx.parse_document!(markdown, @parse)

  @doc "Safe HTML for a Markdown body."
  def to_html(markdown) when is_binary(markdown), do: markdown |> render([]) |> elem(0)

  @doc """
  Safe HTML for a Markdown body, with `@name` mentions of the candidates
  (`{id, name}`) as mention spans, as `{html, mentioned_ids, capped?}`.
  Mentions are resolved on the raw text before parsing, so Markdown
  characters in a name cannot split it; in code, raw HTML and link
  addresses they go back to the text that was typed.
  """
  def render(markdown, candidates) when is_binary(markdown) do
    {marked, refs, capped?} = markdown |> Mentions.strip_marks() |> Mentions.resolve(candidates)

    html =
      marked
      |> MDEx.parse_document!(@parse)
      |> MDEx.traverse_and_update(&image_to_link/1)
      |> MDEx.traverse_and_update(&restore_outside_text(&1, refs))
      |> MDEx.to_html!(
        render: [escape: true, hardbreaks: true],
        syntax_highlight: nil,
        sanitize: @sanitize
      )

    {html, ids} = Mentions.unmark(html, refs)
    {html, ids, capped?}
  end

  # A mention counts only in plain text.
  defp restore_outside_text(node, refs) when refs == %{}, do: node

  # A code block's info string ("```elixir") ends up in an attribute.
  defp restore_outside_text(%MDEx.CodeBlock{literal: literal, info: info} = node, refs),
    do: %{node | literal: Mentions.restore(literal, refs), info: Mentions.restore(info, refs)}

  defp restore_outside_text(%type{literal: literal} = node, refs)
       when type in [MDEx.Code, MDEx.HtmlInline, MDEx.HtmlBlock],
       do: %{node | literal: Mentions.restore(literal, refs)}

  defp restore_outside_text(%MDEx.Link{url: url, title: title, nodes: nodes} = node, refs) do
    %{
      node
      | url: Mentions.restore(url, refs),
        title: Mentions.restore(title, refs),
        nodes: Enum.map(nodes, &restore_all(&1, refs))
    }
  end

  defp restore_outside_text(node, _refs), do: node

  defp restore_all(node, refs) when is_struct(node) do
    node =
      Enum.reduce([:literal, :url, :title, :info], node, fn key, acc ->
        case Map.get(acc, key) do
          value when is_binary(value) -> Map.put(acc, key, Mentions.restore(value, refs))
          _ -> acc
        end
      end)

    case Map.get(node, :nodes) do
      nodes when is_list(nodes) -> Map.put(node, :nodes, Enum.map(nodes, &restore_all(&1, refs)))
      _ -> node
    end
  end

  defp restore_all(other, _refs), do: other

  defp image_to_link(%MDEx.Image{url: url, title: title, nodes: nodes}),
    do: %MDEx.Link{url: url, title: title, nodes: nodes}

  defp image_to_link(node), do: node
end
