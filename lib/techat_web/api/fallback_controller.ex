defmodule TechatWeb.Api.FallbackController do
  @moduledoc """
  Turns what an API action returns when it does not succeed into the error
  shape of `TechatWeb.Api.Errors`. Controllers name it with
  `action_fallback`, so an action can end in a `with` and return its
  `{:error, reason}` as is.
  """
  use TechatWeb, :controller

  alias TechatWeb.Api.Errors

  def call(conn, {:error, :not_found}), do: Errors.not_found(conn)

  def call(conn, {:error, {:bad_param, field}}),
    do: Errors.bad_request(conn, "#{field} has the wrong type or value. See docs/AGENTS-API.md.")

  def call(conn, {:error, :bad_cursor}),
    do: Errors.bad_request(conn, "before and after take a message id.")

  def call(conn, {:error, :bad_key}),
    do:
      Errors.bad_request(
        conn,
        "Idempotency-Key must be 1 to 200 printable ASCII characters with no spaces."
      )

  def call(conn, {:error, %Ecto.Changeset{} = changeset}) do
    {field, {message, opts}} = hd(changeset.errors)
    message = TechatWeb.CoreComponents.translate_error({message, opts})
    Errors.send_error(conn, 422, "invalid_#{field}", "#{field}: #{message}")
  end

  def call(conn, {:error, :too_fast}) do
    conn
    |> put_resp_header("retry-after", "10")
    |> Errors.send_error(429, "rate_limited", "Posting too fast. Wait a few seconds.")
  end

  def call(conn, {:error, :in_progress}) do
    conn
    |> put_resp_header("retry-after", "1")
    |> Errors.send_error(
      409,
      "in_progress",
      "A request with this Idempotency-Key is still being handled. Try again."
    )
  end

  def call(conn, {:error, reason}) when is_atom(reason),
    do: Errors.send_error(conn, 422, Atom.to_string(reason), refusal(reason))

  defp refusal(:archived), do: "This room is archived, so it is read-only."
  defp refusal(:not_in_room), do: "The person asked must be an active person in this room."

  defp refusal(:owner_not_in_room),
    do: "Nobody was named, and this agent's owner is not in the room. Name someone with to."

  defp refusal(:blank), do: "Give q some words to search for."
  defp refusal(:too_long), do: "q is too long. Use 200 characters or fewer."
  defp refusal(:closed), do: "This question is already answered or withdrawn."
  defp refusal(:key_reused), do: "This Idempotency-Key was used for another kind of request."
  defp refusal(_), do: "The request was refused."
end
