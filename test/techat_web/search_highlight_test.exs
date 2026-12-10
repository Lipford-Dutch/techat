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

  test "marks the words of any script that were searched for, and not their neighbours" do
    for {text, query, expected} <- [
          {"Un CAFÉ naïve", "café", "Un <mark>CAFÉ</mark> naïve"},
          {"cafe\u0301 noir", "café", "<mark>cafe\u0301</mark> noir"},
          {"über uns", "uber", "<mark>über</mark> uns"},
          {"Мой мои чай", "мой", "<mark>Мой</mark> мои чай"},
          {"за\u0301мок", "замок", "<mark>за\u0301мок</mark>"},
          {"ο λόγος", "ΛΌΓΟΣ", "ο <mark>λόγος</mark>"},
          {"내일 회의 있어요", "회의", "내일 <mark>회의</mark> 있어요"},
          {"会議 が", "会議", "<mark>会議</mark> が"},
          {"हिन्दी में", "हिन्दी", "<mark>हिन्दी</mark> में"}
        ] do
      {:ok, %{words: words}} = Techat.Search.Query.parse(query)
      assert html(text, words) == expected
    end
  end
end
