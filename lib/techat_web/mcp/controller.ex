defmodule TechatWeb.Mcp.Controller do
  @moduledoc """
  `POST /mcp`: MCP over streamable HTTP for an agent, or a person with a
  personal access token. The router has already found who is acting from
  the bearer token (`TechatWeb.Api.AgentAuth`)
  and checked any `Origin`. This reads the body (at most 64 KB, which the
  endpoint left unread, or a few MB for a call to `attach_file`), counts the request against the agent's limits, and
  hands the one JSON-RPC message to `TechatWeb.Mcp.Protocol`. Every answer
  is `application/json`, or 202 with no body for a notification. Anything
  but POST is 405.
  """
  use TechatWeb, :controller

  alias Techat.Accounts.AgentLimiter
  alias TechatWeb.Api.Parsers
  alias TechatWeb.Mcp.Protocol

  @headers ["mcp-protocol-version", "mcp-method", "mcp-name"]

  @doc "One JSON-RPC message in, its response out."
  def create(conn, _params) do
    with {:ok, body, conn} <- read(conn),
         message = decode(body),
         {:ok, conn} <- limit(conn, message) do
      response =
        case message do
          {:ok, message} -> Protocol.handle(conn.assigns.current_scope, message, headers(conn))
          :error -> Protocol.parse_error()
        end

      reply(conn, response)
    else
      {:reply, conn, response} -> reply(conn, response)
    end
  end

  @doc "Anything but POST: 405, as the MCP specification asks."
  def not_allowed(conn, _params) do
    conn
    |> put_resp_header("allow", "POST")
    |> reply(Protocol.refusal(405, "Send MCP messages with POST."))
  end

  # The body, refused past 64 KB by its length or while it is read. A call
  # to attach_file carries the file in base64, so a body up to
  # `attach_body_max/0` is read, and anything over 64 KB that is not such a
  # call is refused once it is.
  defp read(conn) do
    max = attach_body_max()

    with false <- too_long?(conn, max),
         {:ok, body, conn} <- Plug.Conn.read_body(conn, length: max, read_length: 1_000_000),
         true <- byte_size(body) <= Parsers.max_body() or attach_call?(body) do
      {:ok, body, conn}
    else
      _ -> {:reply, conn, Protocol.refusal(413, too_large())}
    end
  end

  @doc """
  The largest body `/mcp` reads: a call to attach_file with a file of
  #{div(TechatWeb.Mcp.Tools.attach_max_bytes(), 1_000_000)} MB in base64, and room for its other arguments.
  """
  def attach_body_max, do: div(TechatWeb.Mcp.Tools.attach_max_bytes() * 4, 3) + 70_000

  defp attach_call?(body) do
    case Jason.decode(body) do
      {:ok, %{"method" => "tools/call", "params" => %{"name" => "attach_file"}}} -> true
      _ -> false
    end
  end

  defp too_large,
    do:
      "The body is over 64 KB. Send less. A file up to #{div(TechatWeb.Mcp.Tools.attach_max_bytes(), 1_000_000)} MB goes with attach_file; " <>
        "a larger one with POST /api/rooms/:room/files."

  defp too_long?(conn, max) do
    case get_req_header(conn, "content-length") do
      [value | _] ->
        case Integer.parse(value) do
          {n, ""} -> n > max
          _ -> true
        end

      [] ->
        false
    end
  end

  defp decode(body) do
    case Jason.decode(body) do
      {:ok, message} -> {:ok, message}
      {:error, _} -> :error
    end
  end

  # Tool calls that post or ask count as writes; everything else, a body
  # that is not JSON included, as a read.
  defp limit(conn, message) do
    kind =
      case message do
        {:ok, message} -> if Protocol.write?(message), do: :post, else: :read
        :error -> :read
      end

    case AgentLimiter.hit(kind, conn.assigns.current_scope.member.id) do
      :ok ->
        {:ok, conn}

      {:error, seconds} ->
        conn = put_resp_header(conn, "retry-after", Integer.to_string(seconds))

        {:reply, conn,
         Protocol.refusal(
           429,
           "#{TechatWeb.Api.AgentAuth.who(conn.assigns.current_scope.member)} is over its limit. " <>
             "Try again in #{seconds} seconds."
         )}
    end
  end

  defp headers(conn) do
    for name <- @headers, into: %{} do
      case get_req_header(conn, name) do
        [value | _] -> {name, value}
        [] -> {name, nil}
      end
    end
  end

  defp reply(conn, {202, nil}), do: send_resp(conn, 202, "")

  defp reply(conn, {status, response}) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(response))
  end
end
