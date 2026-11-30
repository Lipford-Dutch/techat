defmodule TechatWeb.Api.Errors do
  @moduledoc """
  The one shape of every error under `/api`:
  `{"error": {"code": "...", "message": "..."}}`, always JSON. 400 for a
  malformed request, 401 for a missing, unknown or revoked token, 404 for
  anything the agent may not see, 413 for a body over 64 KB, 422 for a
  refused value and 429 when rate limited.
  """
  import Plug.Conn

  @doc "Sends the error and halts the connection."
  def send_error(conn, status, code, message) do
    body = Jason.encode!(%{error: %{code: code, message: message}})

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, body)
    |> halt()
  end

  @doc "400: the request is not what the API takes."
  def bad_request(
        conn,
        message \\ "The request is malformed. Check it against docs/AGENTS-API.md."
      ),
      do: send_error(conn, 400, "bad_request", message)

  @doc "404, for anything missing or not the agent's to see."
  def not_found(conn),
    do: send_error(conn, 404, "not_found", "Nothing is there, or this agent may not see it.")
end
