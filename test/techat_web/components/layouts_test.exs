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

  describe "after an update" do
    setup %{conn: conn} do
      config = Application.fetch_env!(:techat, TechatWeb.Endpoint)
      latest = %{"assets/js/app.js" => "assets/js/app-2.js"}

      TechatWeb.Endpoint.config_change(
        [{TechatWeb.Endpoint, [cache_static_manifest_latest: latest] ++ config}],
        []
      )

      on_exit(fn -> TechatWeb.Endpoint.config_change([{TechatWeb.Endpoint, config}], []) end)
      Techat.AccountsFixtures.owner_fixture()
      %{conn: sign_in_member(conn, Techat.AccountsFixtures.member_fixture())}
    end

    test "a page still running the old scripts offers a reload and keeps the composer", %{
      conn: conn
    } do
      old = put_connect_params(conn, %{"_track_static" => ["http://x/assets/js/app-1.js"]})
      {:ok, view, _} = live(old, ~p"/rooms/general")
      assert has_element?(view, "#update-ready", "techat was updated")
      assert has_element?(view, "#composer-body")

      current = put_connect_params(conn, %{"_track_static" => ["http://x/assets/js/app-2.js"]})
      {:ok, view, _} = live(current, ~p"/rooms/general")
      refute has_element?(view, "#update-ready")
    end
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
