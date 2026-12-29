defmodule Techat.Chat.MarkdownTest do
  use ExUnit.Case, async: true

  alias Techat.Chat.Markdown

  defp render_html(body), do: elem(Markdown.render(body, []), 0)

  test "a single line break stays a line break" do
    assert render_html("first line\nsecond line") =~ ~r{first line<br\s*/?>\s*second line}
  end

  test "a script tag is shown as text, never run" do
    html = render_html("hi <script>alert(1)</script>")
    refute html =~ "<script"
    assert html =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
  end

  test "raw HTML, inline or as a block, is shown as text" do
    html =
      render_html(
        "<b>bold</b>\n\n<div>\nblock\n</div>\n\n<iframe src=\"https://e.test\"></iframe>"
      )

    refute html =~ "<b>"
    refute html =~ "<div"
    refute html =~ "<iframe"
    assert html =~ "&lt;b&gt;bold&lt;/b&gt;"
  end

  test "an onerror attribute never reaches the page" do
    html =
      render_html(~s{<img src=x onerror="alert(1)"> and <a href="#" onclick="x()">a</a>})

    refute html =~ ~r/<img/
    refute html =~ ~r/<a [^>]*onclick/
    refute html =~ ~r/<[^>]+onerror/
  end

  test "javascript: and data: links lose their target" do
    for url <- [
          "javascript:alert(1)",
          "JaVaScRiPt:alert(1)",
          "data:text/html,<b>x</b>",
          "vbscript:x"
        ] do
      html = render_html("[click](#{url})")
      refute html =~ ~r/href="(?!https?:|mailto:)/i, url
      refute html =~ ~r/javascript:|data:|vbscript:/i, url
    end
  end

  test "a Markdown image is a link, so nothing is fetched" do
    html = render_html(~s{![a cat](https://example.com/cat.png "Cat")})
    refute html =~ "<img"
    assert html =~ ~s(href="https://example.com/cat.png")
    assert html =~ ">a cat</a>"
  end

  test "links open in a new tab with noopener noreferrer nofollow" do
    for source <- ["[site](https://example.com)", "https://example.com"] do
      html = render_html(source)
      assert html =~ ~s(href="https://example.com")
      assert html =~ ~s(target="_blank")
      assert html =~ ~s(rel="noopener noreferrer nofollow")
    end
  end

  test "code blocks and inline code keep their text and the code style" do
    html = render_html("Run `mix test`:\n\n```elixir\nIO.puts(\"<hi>\")\n```")
    assert html =~ "<code>mix test</code>"
    assert html =~ ~r/<pre><code[^>]*>IO.puts\("&lt;hi&gt;"\)/
  end

  test "ordinary Markdown still works" do
    html = render_html("**bold** _it_ ~~gone~~\n\n- one\n- two")
    assert html =~ "<strong>bold</strong>"
    assert html =~ "<em>it</em>"
    assert html =~ "<del>gone</del>"
    assert html =~ "<li>one</li>"
  end

  test "a name inside a bare URL or after URL punctuation is not a mention and keeps the link whole" do
    candidates = [{2, "Will Lipford"}, {3, "Will"}]

    {html, ids, false} =
      Markdown.render(
        "see https://ci.example.com/runs?user=@Will Lipford and nothing else",
        candidates
      )

    assert ids == []
    refute html =~ ~s(class="mention")
    assert html =~ ~s(href="https://ci.example.com/runs?user=@Will")
    assert html =~ ">https://ci.example.com/runs?user=@Will</a>"

    for body <- [
          "https://ci.example.com/runs?@Will",
          "https://ci.example.com/runs?a=1&@Will",
          "https://ci.example.com/runs#@Will",
          "https://ci.example.com/runs:@Will",
          "user=@Will",
          "a&@Will",
          "tag#@Will",
          "label:@Will",
          "[@Will Lipford](https://ci.example.com/runs)"
        ] do
      {rendered, mentioned, false} = Markdown.render(body, candidates)

      assert mentioned == [],
             "expected no mentions for #{inspect(body)}, got #{inspect(mentioned)}"

      refute rendered =~ ~s(class="mention"), "expected no mention span for #{inspect(body)}"
    end

    # A normal mention beside a URL still works.
    {html, ids, false} =
      Markdown.render("hi @Will Lipford see https://ci.example.com/runs?user=@Will", candidates)

    assert ids == [2]
    assert html =~ ~s(<span class="mention" data-mention="2">@Will Lipford</span>)
    assert html =~ ~s(href="https://ci.example.com/runs?user=@Will")
  end
end
