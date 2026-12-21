defmodule TechatWeb.RoomAlertController do
  @moduledoc """
  `POST /hooks/alerts/:id`: an inbound room alert (`Techat.RoomAlerts`).
  The body is read here, raw, so its Standard Webhooks signature can be
  checked over the exact bytes; at most 64 KB. Every answer is JSON:
  201 with the message id, 200 for a `webhook-id` already received, 401
  for an unknown endpoint or a bad signature or token (the same for both),
  413, 422 with a sentence, 429.
  """
  use TechatWeb, :controller

  alias Techat.RoomAlerts

  @max_body 65_536
  @headers ~w(authorization webhook-id webhook-timestamp webhook-signature)

  def create(conn, %{"id" => id}) do
    case Plug.Conn.read_body(conn, length: @max_body, read_length: @max_body) do
      {:ok, body, conn} ->
        headers = Map.new(@headers, &{&1, header(conn, &1)}) |> Map.reject(&is_nil(elem(&1, 1)))

        case RoomAlerts.receive_alert(id, headers, body) do
          {:ok, :duplicate} -> answer(conn, 200, %{"duplicate" => true})
          {:ok, message} -> answer(conn, 201, %{"message_id" => message.id})
          {:error, :unauthorized} -> error(conn, 401, "unauthorized", unauthorized())
          {:error, {:invalid, sentence}} -> error(conn, 422, "invalid", sentence)
          {:error, {:broken, sentence}} -> error(conn, 409, "endpoint_broken", sentence)
          {:error, :too_fast} -> error(conn, 429, "rate_limited", "Too many alerts. Slow down.")
          {:error, _} -> error(conn, 422, "refused", "The room did not take the alert.")
        end

      {:more, _, conn} ->
        error(conn, 413, "too_large", "The body is over 64 KB. Send less.")

      {:error, _} ->
        error(conn, 400, "bad_request", "The body could not be read.")
    end
  end

  defp unauthorized,
    do:
      "Sign the request with this endpoint's secret, or send its token as Authorization: Bearer."

  defp header(conn, name) do
    case get_req_header(conn, name) do
      [value | _] -> value
      [] -> nil
    end
  end

  defp answer(conn, status, body) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(body))
  end

  defp error(conn, status, code, message),
    do: answer(conn, status, %{"error" => %{"code" => code, "message" => message}})
end
