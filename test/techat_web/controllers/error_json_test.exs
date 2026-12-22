defmodule TechatWeb.ErrorJSONTest do
  # Rendering touches no database, so no sandbox: one waiting on SQLite's
  # write lock behind another test failed this on a loaded machine (#126).
  use ExUnit.Case, async: true

  test "renders 404 in the API's error shape" do
    assert TechatWeb.ErrorJSON.render("404.json", %{}) ==
             %{error: %{code: "not_found", message: "Not Found"}}
  end

  test "renders 500" do
    assert TechatWeb.ErrorJSON.render("500.json", %{}) ==
             %{error: %{code: "server_error", message: "Internal Server Error"}}
  end
end
