defmodule TechatWeb.AppControllerTest do
  use TechatWeb.ConnCase

  @sw_path Path.expand("../../../priv/service_worker/sw.js", __DIR__)

  test "the manifest names the app, its colors from the theme and the three icons", %{conn: conn} do
    conn = get(conn, ~p"/manifest.webmanifest")
    assert response_content_type(conn, :json) =~ "application/manifest+json"
    manifest = Jason.decode!(response(conn, 200))

    assert manifest["name"] == "techat"
    assert manifest["short_name"] == "techat"
    assert manifest["display"] == "standalone"
    assert manifest["start_url"] == "/"
    assert manifest["scope"] == "/"
    assert manifest["theme_color"] == TechatWeb.ThemeColors.background("light")
    assert manifest["background_color"] =~ ~r/^#[0-9a-f]{6}$/i

    icons = Map.new(manifest["icons"], &{&1["src"], &1})
    assert icons["/images/icon-192.png"]["sizes"] == "192x192"
    assert icons["/images/icon.png"]["sizes"] == "512x512"
    assert icons["/images/icon-maskable.png"]["purpose"] == "maskable"

    for src <- Map.keys(icons) do
      assert build_conn() |> get(src) |> response(200)
    end
  end

  test "the theme colors are the ones in app.css" do
    css = File.read!(Path.expand("../../../assets/css/app.css", __DIR__))
    assert css =~ "--color-base-100: #{TechatWeb.ThemeColors.background("light")};"
    assert css =~ "--color-base-100: #{TechatWeb.ThemeColors.background("dark")};"
  end

  test "every page links the manifest and the theme colors for light and dark", %{conn: conn} do
    owner_fixture()
    html = conn |> get(~p"/sign-in") |> html_response(200)
    assert html =~ ~s(<link rel="manifest" href="/manifest.webmanifest">)

    assert html =~
             ~s|name="theme-color" media="(prefers-color-scheme: light)" content="#{TechatWeb.ThemeColors.background("light")}"|

    assert html =~
             ~s|name="theme-color" media="(prefers-color-scheme: dark)" content="#{TechatWeb.ThemeColors.background("dark")}"|
  end

  test "the service worker is served from the root as JavaScript, never cached", %{conn: conn} do
    conn = get(conn, "/sw.js")
    assert response(conn, 200) == File.read!(@sw_path)
    assert response_content_type(conn, :javascript) =~ "text/javascript"
    assert get_resp_header(conn, "cache-control") == ["no-cache"]
  end

  # The service worker cannot run here (there is no JavaScript engine in the
  # test suite), so what it may do is checked from its text: it listens for
  # push, notificationclick and pushsubscriptionchange only, caches
  # nothing, opens only the address its same-origin check returns, and
  # fetches only /push/renew, once.
  test "the service worker handles push, notificationclick and a renewal and nothing else" do
    sw = File.read!(@sw_path)
    listeners = Regex.scan(~r/addEventListener\("([a-z]+)"/, sw, capture: :all_but_first)
    assert listeners == [["push"], ["notificationclick"], ["pushsubscriptionchange"]]
    assert length(Regex.scan(~r/fetch\(/, sw)) == 1
    assert sw =~ ~s{await fetch("/push/renew", {}
    assert sw =~ ~s{credentials: "same-origin"}

    for word <- [
          "caches.",
          "importScripts",
          "eval(",
          "skipWaiting",
          ~s("sync"),
          ~s("fetch")
        ] do
      refute sw =~ word, word
    end

    assert sw =~ "const target = sameOriginUrl(path, origin)"
    assert length(Regex.scan(~r/openWindow\(|navigate\(/, sw)) == 2
    assert sw =~ "self.clients.openWindow(target)"
    assert sw =~ ".navigate(target)"
    assert sw =~ "return url.origin === origin ? url.href : home"
  end
end
