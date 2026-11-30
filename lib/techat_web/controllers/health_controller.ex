defmodule TechatWeb.HealthController do
  @moduledoc "`GET /healthz` for uptime checks and the acceptance script."
  use TechatWeb, :controller

  def show(conn, _params) do
    case Techat.Health.check() do
      :ok -> send_resp(conn, 200, "ok")
      {:error, _reason} -> send_resp(conn, 503, "database unavailable")
    end
  end
end
