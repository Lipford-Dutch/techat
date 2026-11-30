defmodule TechatWeb.Api.NotFoundController do
  @moduledoc "Every path or method under `/api` that is not a route: the API's JSON 404."
  use TechatWeb, :controller

  def show(conn, _params), do: TechatWeb.Api.Errors.not_found(conn)
end
