defmodule TechatWeb.ErrorJSONTest do
  use TechatWeb.ConnCase, async: true

  test "renders 404 in the API's error shape" do
    assert TechatWeb.ErrorJSON.render("404.json", %{}) ==
             %{error: %{code: "not_found", message: "Not Found"}}
  end

  test "renders 500" do
    assert TechatWeb.ErrorJSON.render("500.json", %{}) ==
             %{error: %{code: "server_error", message: "Internal Server Error"}}
  end
end
