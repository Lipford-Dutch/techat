defmodule TechatWeb.HomeLiveTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  # Any http(s) URL is another host, except the SVG namespace, which is not a fetch.
  @outside_url ~r{https?://(?!www\.w3\.org/2000/svg)[^\s"'<>)]+}

  test "renders the placeholder in the app layout with the theme toggle", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#home h1", "techat")
    assert has_element?(view, "header a[href='/']", "techat")
    assert has_element?(view, "button[data-phx-theme='system'][aria-label]")
    assert has_element?(view, "button[data-phx-theme='light'][aria-label]")
    assert has_element?(view, "button[data-phx-theme='dark'][aria-label]")
  end

  test "the page names no other host", %{conn: conn} do
    html = conn |> get(~p"/") |> html_response(200)

    assert Regex.scan(@outside_url, html) == []
  end

  test "the stylesheet source names no other host and uses the local fonts" do
    css = File.read!("assets/css/app.css")
    without_comments = Regex.replace(~r{/\*.*?\*/}s, css, "")

    assert Regex.scan(@outside_url, without_comments) == []
    assert css =~ ~s|url("/fonts/source-sans-3/SourceSans3VF-Upright.woff2")|
    assert css =~ ~s|url("/fonts/jetbrains-mono/JetBrainsMono-Regular.woff2")|

    for font <- [
          "source-sans-3/SourceSans3VF-Upright.woff2",
          "source-sans-3/OFL.txt",
          "jetbrains-mono/JetBrainsMono-Regular.woff2",
          "jetbrains-mono/OFL.txt"
        ] do
      assert File.exists?(Path.join("priv/static/fonts", font)),
             "missing priv/static/fonts/#{font}"
    end
  end
end
