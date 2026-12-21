defmodule TechatWeb.LinkController do
  use TechatWeb, :controller
  alias Techat.{Link, Limiter}
  alias Techat.Link.{Contract, Events, PairLimiter, Rooms}
  alias Techat.Webhooks.Signature

  @scopes %{previews: "previews:read", feed: "events:read", push: "events:write"}
  plug :authenticate when action not in [:pair, :discovery]

  def discovery(conn, _), do: json(conn, Link.discovery())

  def pair(conn, _) do
    with :ok <- Limiter.hit(PairLimiter, conn.remote_ip, 60, 10000),
         true <- Limiter.count(PairLimiter, conn.remote_ip, 60, 2) <= 10 do
      with {:ok, raw, _} <- read_body(conn, length: 1_048_576),
           {:ok, r} <- decode(raw),
           {:ok, response} <- Link.pair(r) do
        conn |> put_status(201) |> json(response)
      else
        e -> error(conn, e)
      end
    else
      _ -> conn |> put_resp_header("retry-after", "60") |> error(:rate_limited)
    end
  end

  defp authenticate(conn, _) do
    action = action_name(conn)
    c = Link.auth(header(conn, "authorization"))

    cond do
      is_nil(c) -> error(conn, :unauthorized)
      c.status == "revoked" and action != :disconnect -> error(conn, :connection_revoked)
      action in [:disconnect, :connection] -> assign(conn, :link, c)
      c.status == "paused" -> error(conn, :connection_paused)
      @scopes[action] not in c.granted["granted_to_peer"] -> error(conn, :scope_missing)
      true -> assign(conn, :link, c)
    end
  end

  def connection(conn, _), do: json(conn, Link.document(conn.assigns.link))

  def disconnect(conn, _) do
    c = conn.assigns.link

    json(
      conn,
      Link.document(if(c.status == "revoked", do: c, else: Link.revoke(c, "peer_revoked")))
    )
  end

  def previews(conn, _) do
    with {:ok, raw, _} <- read_body(conn, length: 1_048_576),
         {:ok, r} <- decode(raw),
         true <- Contract.valid?("previews-request", r) do
      json(conn, Rooms.previews(conn.assigns.link, r["refs"]))
    else
      e -> error(conn, e)
    end
  end

  def feed(conn, params) do
    case Events.page(conn.assigns.link, params) do
      doc when is_map(doc) -> json(conn, doc)
      e -> error(conn, e)
    end
  end

  def push(conn, _) do
    c = conn.assigns.link
    id = header(conn, "webhook-id")
    ts = header(conn, "webhook-timestamp")

    with {:ok, raw, _} <- read_body(conn, length: 1_048_576),
         true <- Regex.match?(~r/\A[0-9]{1,12}\z/, ts || "") || :timestamp_out_of_window,
         {:ok, {secret, _}} <- Link.secrets(c),
         :ok <- Signature.verify(secret, id, ts, header(conn, "webhook-signature") || "", raw),
         {:ok, %{"id" => ^id} = event} <- decode(raw),
         :ok <- Events.accept(c, event) do
      json(conn, %{})
    else
      {:error, :paused} -> error(conn, :connection_paused)
      {:error, :stale} -> error(conn, :timestamp_out_of_window)
      {:error, _} -> error(conn, :signature_invalid)
      e -> error(conn, e)
    end
  end

  defp header(conn, name) do
    case get_req_header(conn, name) do
      [v] -> v
      _ -> nil
    end
  end

  defp decode(raw) do
    case Jason.decode(raw) do
      {:ok, %{"protocol" => "link/v1"} = r} -> {:ok, r}
      {:ok, %{"protocol" => _}} -> :protocol_unsupported
      _ -> :invalid_request
    end
  end

  @errors %{
    invalid_request: 400,
    protocol_unsupported: 400,
    pairing_code_invalid: 400,
    address_not_allowed: 403,
    unauthorized: 401,
    connection_revoked: 401,
    signature_invalid: 401,
    timestamp_out_of_window: 401,
    scope_missing: 403,
    connection_paused: 423,
    cursor_expired: 410,
    rate_limited: 429
  }
  defp error(conn, e) do
    code = if Map.has_key?(@errors, e), do: e, else: :invalid_request
    message = code |> Atom.to_string() |> String.replace("_", " ") |> String.capitalize()

    conn
    |> put_status(@errors[code])
    |> json(%{error: %{code: code, message: message <> "."}})
    |> halt()
  end
end
