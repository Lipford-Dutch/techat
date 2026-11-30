defmodule TechatWeb.ErrorHTMLTest do
  @moduledoc """
  The 404 and 500 pages: the signed-out layout (logo, one sentence, a link
  to the start page), whole pages that need no LiveView, session or
  database; `/api` and `/mcp` errors stay JSON.
  """
  use TechatWeb.ConnCase

  import Phoenix.Template, only: [render_to_string: 4]

  defp assert_page(html, title, sentence) do
    assert html =~ "<!DOCTYPE html>"
    assert html =~ ~s(<h1 class="text-display font-semibold">#{title}</h1>)
    assert html =~ sentence
    assert html =~ ~s(id="error-home" href="/")
    assert html =~ "/images/techat-logo.svg"
    assert html =~ "/images/techat-logo-on-dark.svg"
    assert html =~ "/assets/css/app.css"
    assert html =~ "/assets/js/theme.js"
    # No LiveView, no app script, no form: nothing that needs the app running.
    refute html =~ "data-phx"
    refute html =~ "/assets/js/app.js"
    refute html =~ "csrf"
  end

  test "the 404 and 500 pages render on their own" do
    assert_page(
      render_to_string(TechatWeb.ErrorHTML, "404", "html", []),
      "Not Found",
      "Nothing is at this address."
    )

    assert_page(
      render_to_string(TechatWeb.ErrorHTML, "500", "html", []),
      "Internal Server Error",
      "Something went wrong on the server."
    )
  end

  test "a missing page, signed out", %{conn: conn} do
    body = conn |> get("/no-such-page") |> html_response(404)
    assert_page(body, "Not Found", "Nothing is at this address.")
  end

  test "a missing page, signed in", %{conn: conn} do
    %{conn: conn} = register_and_sign_in_member(%{conn: conn})
    body = conn |> get("/no-such-page") |> html_response(404)
    assert_page(body, "Not Found", "Nothing is at this address.")
  end

  test "a missing room answers the same page", %{conn: conn} do
    %{conn: conn} = register_and_sign_in_member(%{conn: conn})

    {404, _headers, body} =
      assert_error_sent(404, fn -> get(conn, "/rooms/no-such-room") end)

    assert_page(body, "Not Found", "Nothing is at this address.")
  end

  test "/api and /mcp errors stay JSON, whatever the browser asks for", %{conn: conn} do
    for path <- ["/api/no-such-thing", "/mcp/no-such-thing"] do
      conn = conn |> recycle() |> put_req_header("accept", "text/html") |> get(path)
      assert conn.status in [404, 405]
      assert [type | _] = get_resp_header(conn, "content-type")
      assert type =~ "application/json"
      refute conn.resp_body =~ "<html"
    end
  end
end
