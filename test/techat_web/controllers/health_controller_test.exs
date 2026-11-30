defmodule TechatWeb.HealthControllerTest do
  use TechatWeb.ConnCase

  test "GET /healthz answers ok", %{conn: conn} do
    conn = get(conn, ~p"/healthz")
    assert response(conn, 200) == "ok"
  end
end
