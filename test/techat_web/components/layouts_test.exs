defmodule TechatWeb.LayoutsTest do
  use TechatWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias TechatWeb.Layouts

  test "the mark takes its colors from the theme and is hidden from screen readers" do
    html = render_component(&Layouts.logo_mark/1, class: "size-6")

    assert html =~ "fill-primary"
    assert html =~ "fill-secondary"
    assert html =~ ~s(aria-hidden="true")
    refute html =~ "#"
  end

  test "the full logo has a file for each theme and names techat" do
    html = render_component(&Layouts.logo/1, %{})

    assert html =~ "/images/techat-logo.svg"
    assert html =~ "/images/techat-logo-on-dark.svg"
    assert html =~ ~s(alt="techat")
  end

  test "the signed-out page links the icons and shows the logo", %{conn: conn} do
    html = conn |> get(~p"/setup") |> html_response(200)

    assert html =~ ~s(href="/favicon.ico")
    assert html =~ ~s(href="/images/icon.svg")
    assert html =~ ~s(href="/images/apple-touch-icon.png")
    assert html =~ "/images/techat-logo.svg"
  end

  test "the icon and logo files are served", %{conn: conn} do
    for path <- ~w(/favicon.ico /images/icon.svg /images/icon.png /images/icon-192.png
          /images/icon-maskable.png /images/apple-touch-icon.png /images/techat-logo.svg
          /images/techat-logo-on-dark.svg /images/techat-mark.svg /images/techat-mark-on-dark.svg
          /images/techat-mark-white.svg) do
      assert conn |> get(path) |> response(200)
    end
  end
end
