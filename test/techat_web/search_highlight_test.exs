defmodule TechatWeb.SearchHighlightTest do
  use ExUnit.Case, async: true

  alias TechatWeb.SearchHighlight

  defp html(text, words) do
    text |> SearchHighlight.excerpt(words) |> Phoenix.HTML.safe_to_string()
  end

  test "marks the matched words and leaves the rest as typed" do
    assert html("Meet at the café on Friday", ["cafe", "friday"]) ==
             "Meet at the <mark>café</mark> on <mark>Friday</mark>"
  end

  test "escapes the text first, so markup in a message is shown, never run" do
    out = html("<script>alert(1)</script> & <b>bold</b>", ["alert", "script"])

    assert out ==
             "&lt;<mark>script</mark>&gt;<mark>alert</mark>(1)&lt;/<mark>script</mark>&gt; &amp; &lt;b&gt;bold&lt;/b&gt;"

    refute out =~ "<script"
    refute out =~ "<b>"
  end

  test "a quote or attribute in the text cannot break out of the page" do
    out = html(~s|" onmouseover="alert(1)" x|, ["x"])
    assert out =~ "&quot; onmouseover=&quot;alert(1)&quot; <mark>x</mark>"
  end

  test "words that were not searched for are not marked" do
    assert html("alphabet alpha", ["alpha"]) == "alphabet <mark>alpha</mark>"
    assert html("nothing here", []) == "nothing here"
  end

  test "a long message is cut around its first match, with an ellipsis each side" do
    text = String.duplicate("filler ", 100) <> "needle " <> String.duplicate("filler ", 100)
    out = html(text, ["needle"])

    assert out =~ "<mark>needle</mark>"
    assert String.starts_with?(out, "…")
    assert String.ends_with?(out, "…")
    assert String.length(out) < 400
  end

  test "a match near the start has no leading ellipsis" do
    out = html("needle " <> String.duplicate("filler ", 100), ["needle"])
    refute String.starts_with?(out, "…")
    assert String.ends_with?(out, "…")
  end

  test "a short message is shown whole" do
    assert html("short needle", ["needle"]) == "short <mark>needle</mark>"
  end
end
