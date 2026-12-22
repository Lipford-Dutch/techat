defmodule TechatWeb.Api.Errors do
  @moduledoc """
  The one shape of every error under `/api`:
  `{"error": {"code": "...", "message": "..."}}`, always JSON. 400 for a
  malformed request, 401 for a missing, unknown or revoked token, 404 for
  anything the agent may not see, 413 for a body over 64 KB, 422 for a
  refused value and 429 when rate limited.

  The connector routes (`/api/connector`) answer in their contract's
  shape instead, `{"error": "..."}` (`docs/CONNECTOR-API.md`), because the
  connector reads the message as text.
  """
  import Plug.Conn

  @doc "Sends the error and halts the connection."
  def send_error(conn, status, code, message) do
    body =
      if connector_path?(conn),
        do: Jason.encode!(%{error: message}),
        else: Jason.encode!(%{error: %{code: code, message: message}})

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, body)
    |> halt()
  end

  @doc "True for a path under `/api/connector`."
  def connector_path?(%Plug.Conn{path_info: ["api", "connector" | _]}), do: true
  def connector_path?(_conn), do: false

  @doc "400: the request is not what the API takes."
  def bad_request(
        conn,
        message \\ "The request is malformed. Check it against docs/AGENTS-API.md."
      ),
      do: send_error(conn, 400, "bad_request", message)

  @doc "404, for anything missing or not the agent's to see."
  def not_found(conn) do
    if connector_path?(conn),
      do: send_error(conn, 404, "not_found", "No such work request for this connector's agents."),
      else: send_error(conn, 404, "not_found", "Nothing is there, or this agent may not see it.")
  end

  @doc "What a refusal from a context means, in a sentence an agent can act on."
  def refusal(:archived), do: "This room is archived, so it is read-only."
  def refusal(:not_in_room), do: "The person asked must be an active person in this room."

  def refusal(:owner_not_in_room),
    do: "Nobody was named, and this agent's owner is not in the room. Name someone with to."

  def refusal(:blank), do: "Give q some words to search for."
  def refusal(:too_long), do: "q is too long. Use 200 characters or fewer."
  def refusal(:closed), do: "This question is already answered or withdrawn."
  def refusal(:key_reused), do: "This Idempotency-Key was used for another kind of request."
  def refusal(:already_asked), do: "This agent already has an open request for that message."
  def refusal(:agent_not_in_room), do: "That agent is not in this room."
  def refusal(:not_joined), do: "Join the room first."
  def refusal(:one_agent), do: "Mention exactly one agent in the room."

  def refusal(:unknown_reaction),
    do: "Unknown reaction. Use one of: #{Enum.join(Techat.Chat.Reactions.keys(), ", ")}."

  def refusal(:pin_limit), do: "This room already has 5 pinned messages. Unpin one first."
  def refusal(_), do: "The request was refused."
end
