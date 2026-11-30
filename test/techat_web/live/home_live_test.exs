defmodule TechatWeb.HomeLiveTest do
  use TechatWeb.ConnCase

  import Phoenix.LiveViewTest

  # Any http(s) URL is another host, except the SVG namespace, which is not a fetch.
  @outside_url ~r{https?://(?!www\.w3\.org/2000/svg)[^\s"'<>)]+}

  describe "signed in" do
    setup :register_and_sign_in_member

    test "renders the app layout: skip link, landmarks, sidebar and the theme toggle",
         %{conn: conn, member: member} do
      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, ~s(a[href="#main"]), "Skip to content")
      assert has_element?(view, ~s(nav#sidebar[aria-label="Main"]))
      assert has_element?(view, "main#main #home h1", "No rooms yet")
      assert has_element?(view, "#room-list")
      assert has_element?(view, "#signed-in-member", member.name)
      assert has_element?(view, ~s(#sidebar a[href="/profile"]))
      assert has_element?(view, ~s(#sidebar a[href="/sign-out"][data-method="delete"]))
      assert has_element?(view, ~s(button#sidebar-open[aria-controls="sidebar"][aria-label]))
      assert has_element?(view, "button[data-phx-theme='system'][aria-label]")
      assert has_element?(view, "button[data-phx-theme='light'][aria-label]")
      assert has_element?(view, "button[data-phx-theme='dark'][aria-label]")
    end

    test "the page names no other host", %{conn: conn} do
      html = conn |> get(~p"/") |> html_response(200)
      assert Regex.scan(@outside_url, html) == []
    end

    test "a name is escaped everywhere it is shown, including the title", %{
      conn: conn,
      member: member
    } do
      Techat.Accounts.update_name(Techat.Accounts.Scope.for_member(member), %{
        "name" => "<script>alert(1)</script>"
      })

      html = conn |> get(~p"/profile") |> html_response(200)
      refute html =~ "<script>alert(1)</script>"
      assert html =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
    end
  end

  test "signed-out pages have no sidebar and use the display style", %{conn: conn} do
    owner_fixture()
    {:ok, view, _html} = live(conn, ~p"/sign-in")

    refute has_element?(view, "#sidebar")
    assert has_element?(view, "main#main h1.text-display", "Sign in")
    assert has_element?(view, ~s(a[href="#main"]))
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

  test "no template or component holds a color value" do
    for path <- Path.wildcard("lib/techat_web/**/*.{ex,heex}") do
      refute File.read!(path) =~ ~r/#[0-9a-fA-F]{6}\b|rgb\(|oklch\(/,
             "#{path} holds a color value"
    end
  end
end
