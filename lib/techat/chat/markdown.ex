defmodule Techat.Chat.Markdown do
  @moduledoc """
  Turns a message's Markdown into HTML that is safe to show. Raw HTML is
  shown as text, images become plain links (nothing is fetched from another
  host), links open in a new tab with `rel="noopener noreferrer nofollow"`,
  and only http, https and mailto links survive. The output then goes
  through MDEx's sanitiser, so nothing outside its allowlist reaches a page.
  """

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

  @doc "Safe HTML for a Markdown body."
  def to_html(markdown) when is_binary(markdown) do
    markdown
    |> MDEx.parse_document!(@parse)
    |> MDEx.traverse_and_update(&image_to_link/1)
    |> MDEx.to_html!(render: [escape: true], syntax_highlight: nil, sanitize: @sanitize)
  end

  defp image_to_link(%MDEx.Image{url: url, title: title, nodes: nodes}),
    do: %MDEx.Link{url: url, title: title, nodes: nodes}

  defp image_to_link(node), do: node
end
